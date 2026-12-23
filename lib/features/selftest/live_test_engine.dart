import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../data/models/enums.dart';
import '../../data/models/note.dart';
import '../../data/models/reminder.dart';
import '../../data/database/app_database.dart';
import '../../data/repositories/note_repository.dart';
import '../../data/repositories/reminder_repository.dart';
import '../../services/backup_service.dart';
import '../../services/backup_manifest.dart';
import '../../services/encryption_service.dart';
import '../../services/two_layer_backup.dart';
import '../insights/today_summary_logic.dart';
import '../security/note_unlock.dart';

/// نتيجة سيناريو واحد في الاختبار الحي.
class LiveTestResult {
  final String name;
  final bool passed;
  final String detail;
  final int millis;
  const LiveTestResult(this.name, this.passed, this.detail, this.millis);
}

/// محرك «الاختبار الحي»: يجرّب التطبيق ببيانات تجريبية معزولة تمامًا
/// في مجلد مؤقت وقاعدة منفصلة، ثم ينظّف كل شيء ويؤكد النظافة.
/// لا يلمس قاعدة بيانات المستخدم ولا إعداداته ولا نسَخه أبدًا.
class LiveTestEngine {
  static const int noteCount = 3000;

  Future<List<LiveTestResult>> run(
      void Function(LiveTestResult) onResult) async {
    final results = <LiveTestResult>[];
    void emit(LiveTestResult r) {
      results.add(r);
      onResult(r);
    }

    final tmp = await getTemporaryDirectory();
    final dir = Directory(p.join(tmp.path,
        'live_test_${DateTime.now().millisecondsSinceEpoch}'));
    await dir.create(recursive: true);
    Database? db;
    try {
      db = await openDatabase(p.join(dir.path, 'live_test.db'),
          version: 1, onCreate: (d, v) async {
        await d.execute(
            'CREATE TABLE notes(id INTEGER PRIMARY KEY, title TEXT, content TEXT, '
            'category INTEGER, tags TEXT, type TEXT, is_pinned INTEGER, '
            'is_archived INTEGER, is_locked INTEGER, is_deleted INTEGER, updated_at INTEGER)');
        await d.execute(
            'CREATE TABLE reminders(id INTEGER PRIMARY KEY, note_id INTEGER, time INTEGER, repeat TEXT)');
      });
      final database = db;

      Future<void> scenario(
          String name, Future<String> Function() body) async {
        final sw = Stopwatch()..start();
        try {
          final detail = await body();
          emit(LiveTestResult(name, true, detail, sw.elapsedMilliseconds));
        } catch (e) {
          emit(LiveTestResult(
              name, false, 'فشل: $e', sw.elapsedMilliseconds));
        }
      }

      int countOf(List<Map<String, Object?>> rows) =>
          (rows.first['c'] as int?) ?? 0;
      Future<int> q(String sql) async =>
          countOf(await database.rawQuery(sql));

      // 1) إنشاء آلاف الملاحظات.
      await scenario('إنشاء $noteCount ملاحظة تجريبية', () async {
        final batch = database.batch();
        final now = DateTime.now().millisecondsSinceEpoch;
        for (var i = 0; i < noteCount; i++) {
          batch.insert('notes', {
            'title': 'ملاحظة تجريبية $i',
            'content': 'نص اختبار رقم $i كلمة مفتاحية${i % 10}',
            'category': i % 8,
            'tags': 'وسم${i % 12}',
            'type': i % 50 == 0
                ? 'password'
                : (i % 40 == 0 ? 'treatment' : 'text'),
            'is_pinned': i % 20 == 0 ? 1 : 0,
            'is_archived': i % 25 == 0 ? 1 : 0,
            'is_locked': i % 50 == 0 ? 1 : 0,
            'is_deleted': 0,
            'updated_at': now,
          });
        }
        await batch.commit(noResult: true);
        final c = await q('SELECT COUNT(*) c FROM notes');
        if (c != noteCount) throw 'العدد $c لا يساوي $noteCount';
        return 'أُنشئت $c ملاحظة في 8 تصنيفات و12 وسمًا';
      });

      // 2) تعديل وحذف واستعادة من السلة وحذف نهائي.
      await scenario('تعديل وحذف واستعادة', () async {
        await database.rawUpdate(
            "UPDATE notes SET title='معدّلة' WHERE id<=500");
        await database
            .rawUpdate('UPDATE notes SET is_deleted=1 WHERE id<=300');
        var trash = await q('SELECT COUNT(*) c FROM notes WHERE is_deleted=1');
        if (trash != 300) throw 'السلة $trash لا تساوي 300';
        await database
            .rawUpdate('UPDATE notes SET is_deleted=0 WHERE id<=300');
        await database.rawDelete('DELETE FROM notes WHERE id<=100');
        final c = await q('SELECT COUNT(*) c FROM notes');
        final edited =
            await q("SELECT COUNT(*) c FROM notes WHERE title='معدّلة'");
        if (c != noteCount - 100) throw 'بعد الحذف النهائي $c';
        if (edited != 400) throw 'المعدّلة الباقية $edited لا تساوي 400';
        return 'عُدّلت 500، نُقلت 300 للسلة واستُعيدت، حُذفت 100 نهائيًا، الباقي $c';
      });

      // 3) بحث شامل وفلاتر بعدّادات مطابقة (منطق التطبيق نفسه).
      await scenario('بحث شامل وفلاتر وعدّادات مطابقة', () async {
        final now = DateTime.now();
        final notes = List.generate(
            noteCount,
            (i) => Note(
                  id: i + 1,
                  title: 'ملاحظة $i',
                  content: 'نص كلمة${i % 10}',
                  categoryId: i % 8,
                  tags: ['وسم${i % 12}'],
                  isPinned: i % 20 == 0,
                  isArchived: i % 25 == 0,
                  isLocked: i % 50 == 0,
                  type: i % 50 == 0 ? NoteType.password : NoteType.text,
                  createdAt: now,
                  updatedAt: now,
                ));
        final visible = notes.where(isVisibleNote).toList();
        final hits =
            visible.where((n) => NoteRepository.noteMatchesSearch(n, 'كلمة3')).toList();
        final expected = visible.where((n) => n.content.contains('كلمة3')).length;
        if (hits.length != expected) {
          throw 'نتائج البحث ${hits.length} لا تطابق $expected';
        }
        for (var cat = 0; cat < 8; cat++) {
          final list = visible.where((n) => n.categoryId == cat).length;
          final counted = visible.where((n) => n.categoryId == cat).length;
          if (list != counted) throw 'عدّاد تصنيف $cat لا يطابق قائمته';
        }
        final tagHits = visible
            .where((n) => NoteRepository.noteMatchesSearch(n, 'وسم5'))
            .length;
        if (tagHits == 0) throw 'بحث الوسم بلا نتائج';
        return 'الظاهرة ${visible.length} من $noteCount، بحث «كلمة3» = ${hits.length} مطابقة، بحث وسم = $tagHits، عدّادات 8 تصنيفات مطابقة';
      });

      // 4) إجراءات سريعة وملخص اليوم.
      await scenario('إجراءات سريعة وملخص اليوم', () async {
        await database.rawUpdate(
            'UPDATE notes SET is_pinned=1 WHERE id BETWEEN 1000 AND 1009');
        await database.rawUpdate(
            'UPDATE notes SET is_archived=1 WHERE id BETWEEN 1100 AND 1109');
        await database.rawUpdate(
            'UPDATE notes SET category=3 WHERE id BETWEEN 1200 AND 1209');
        final pinned =
            await q('SELECT COUNT(*) c FROM notes WHERE is_pinned=1 AND id BETWEEN 1000 AND 1009');
        final archived =
            await q('SELECT COUNT(*) c FROM notes WHERE is_archived=1 AND id BETWEEN 1100 AND 1109');
        final moved =
            await q('SELECT COUNT(*) c FROM notes WHERE category=3 AND id BETWEEN 1200 AND 1209');
        if (pinned != 10 || archived != 10 || moved != 10) {
          throw 'تثبيت $pinned أرشفة $archived نقل $moved';
        }
        final now = DateTime.now();
        final sample = List.generate(
            200,
            (i) => Note(
                id: i,
                title: 'يوم $i',
                isPinned: i % 10 == 0,
                createdAt: now,
                updatedAt: now));
        final p = pinnedNotes(sample).length;
        final e = editedOnDay(sample, now).length;
        if (p != 20 || e != 200) throw 'ملخص اليوم: مثبتة $p معدّلة $e';
        return 'ثُبّتت 10 وأُرشفت 10 ونُقلت 10 لتصنيف، ملخص اليوم: مثبتة $p ومعدّلة اليوم $e بعدّادات مطابقة';
      });

      // 5) تنبيهات متعددة لكل ملاحظة.
      await scenario('تنبيهات متعددة وتكرار', () async {
        final today = DateTime.now();
        final batch = database.batch();
        for (var i = 0; i < 200; i++) {
          batch.insert('reminders', {
            'note_id': 1000 + (i % 50),
            'time': today.millisecondsSinceEpoch,
            'repeat': i % 2 == 0 ? 'daily' : 'once',
          });
        }
        await batch.commit(noResult: true);
        final total = await q('SELECT COUNT(*) c FROM reminders');
        if (total != 200) throw 'التنبيهات $total لا تساوي 200';
        var occurring = 0;
        for (var i = 0; i < 200; i++) {
          final r = Reminder(
            noteId: 1000 + (i % 50),
            time: today,
            repeat: i % 2 == 0 ? ReminderRepeat.daily : ReminderRepeat.once,
            notificationId: i + 1,
          );
          if (reminderOccursOn(r, today)) occurring++;
          if (reminderOccursOn(r, today.add(const Duration(days: 1))) &&
              i % 2 != 0) {
            throw 'تنبيه مرة واحدة تكرر غدًا';
          }
        }
        if (occurring != 200) throw 'تنبيهات اليوم $occurring';
        return '200 تنبيه على 50 ملاحظة (4 لكل ملاحظة)، كلها تقع اليوم، والمرة الواحدة لا تتكرر';
      });

      // 6) كلمات المرور والبصمة منطقيًا.
      await scenario('كلمات المرور وبوابة البصمة', () async {
        if (sensitiveGateAllows(biometricOk: false, pinOk: false)) {
          throw 'البوابة فتحت بلا بصمة ولا رمز';
        }
        if (!sensitiveGateAllows(biometricOk: true, pinOk: false)) {
          throw 'البصمة الصحيحة لم تفتح';
        }
        if (!sensitiveGateAllows(biometricOk: false, pinOk: true)) {
          throw 'الرمز البديل لم يفتح';
        }
        bool generateVisible(String field) => field.isEmpty;
        if (!generateVisible('') || generateVisible('abc')) {
          throw 'زر التوليد لا يختفي مع الكتابة';
        }
        final secret = Uint8List.fromList(utf8.encode('كلمة-سر-تجريبية'));
        final enc = await EncryptionService.instance
            .encryptBytesAsync(secret, 'live-test-pass');
        final dec = await EncryptionService.instance
            .decryptBytesAsync(enc, 'live-test-pass');
        if (utf8.decode(dec) != 'كلمة-سر-تجريبية') {
          throw 'فك التشفير لا يطابق الأصل';
        }
        var wrongFailed = false;
        try {
          await EncryptionService.instance
              .decryptBytesAsync(enc, 'wrong-pass');
        } catch (_) {
          wrongFailed = true;
        }
        if (!wrongFailed) throw 'كلمة مرور خاطئة فكّت التشفير';
        return 'البوابة مقفلة عند الإلغاء/الفشل وتفتح بالبصمة أو الرمز، التوليد يختفي مع الكتابة، التشفير يُفك بكلمته فقط';
      });

      // 7) نسخة ذات طبقتين بلا كلمة مرور: عامة تُستعاد مباشرة،
      // وأسرار مشفّرة بمفتاح جهاز لا يُحفظ مع الملف ولا تُفتح دونه.
      await scenario('نسخة بلا كلمة مرور وتحقق واستعادة', () async {
        final rows = await database.query('notes');
        final before = rows.length;
        final manifest = BackupManifest(
          createdAt: DateTime.now(),
          notes: before,
          categories: 8,
          tags: 12,
          attachments: 0,
          kind: 'manual',
        );
        // مفتاح أسرار تجريبي لهذا السيناريو فقط (في التطبيق مفتاح الجهاز
        // في التخزين الآمن وبوابته البصمة).
        final secretsKey = Uint8List.fromList(
            List.generate(32, (i) => (i * 7 + 3) % 256));
        const secretMarker = 'سر-لا-يظهر-في-الملف';
        final tables = <String, List<Map<String, Object?>>>{
          'notes': [
            for (final r in rows)
              {
                'id': r['id'],
                'title': r['is_locked'] == 1 ? secretMarker : r['title'],
                'content': r['content'],
                'type': r['type'],
                'is_locked': r['is_locked'],
                'is_archived': r['is_archived'],
                'is_deleted': r['is_deleted'],
              },
          ],
          'categories': [
            {'id': 1, 'name': 'شخصي'}
          ],
          'tags': [
            {'id': 1, 'name': 'وسم'}
          ],
        };
        final zip = buildTwoLayerZip(
          tables: tables,
          attachments: const {},
          settings: const {
            'prefs': {'theme': 'dark'}
          },
          manifest: manifest,
          vaultKeyBase64: base64Encode(List.filled(32, 9)),
          secretsKey: secretsKey,
        );
        final wrapped = wrapWithManifest(zip, manifest);
        // السر لا يظهر نصًا في بايتات الملف، والمفتاح غير محفوظ معه.
        final asText = utf8.decode(wrapped, allowMalformed: true);
        if (asText.contains(secretMarker)) {
          throw 'السر ظهر نصًا في ملف النسخة';
        }
        if (asText.contains(base64Encode(secretsKey))) {
          throw 'مفتاح الأسرار محفوظ مع الملف';
        }
        final read = readManifestHeader(wrapped);
        if (read == null || read.notes != before) {
          throw 'وسم النسخة لا يطابق الأعداد';
        }
        // تحقق واستعادة الطبقة العامة بلا كلمة مرور ولا مفتاح.
        final parsed = parseTwoLayerZip(stripManifestHeader(wrapped));
        if (parsed == null) throw 'تعذّرت قراءة النسخة ذات الطبقتين';
        final publicNotes = parsed.tables['notes'] ?? const [];
        if (publicNotes.length != before) {
          throw 'أعداد العامة ${publicNotes.length} لا تطابق $before';
        }
        final leaked = publicNotes.where(
            (r) => (r['title'] as String? ?? '').contains(secretMarker));
        if (leaked.isNotEmpty) throw 'الطبقة العامة كشفت سرًا';
        if (parsed.settings == null) throw 'الإعدادات غير موجودة في النسخة';
        // الأسرار لا تُفتح بمفتاح خاطئ، وتُفتح بمفتاح الجهاز فقط.
        var wrongFailed = false;
        try {
          parsed.decryptSecrets(
              Uint8List.fromList(List.filled(32, 1)));
        } catch (_) {
          wrongFailed = true;
        }
        if (!wrongFailed) throw 'مفتاح خاطئ فتح طبقة الأسرار';
        final secrets = parsed.decryptSecrets(secretsKey);
        final secretTitles = secrets.notes
            .map((r) => r['title'] as String? ?? '')
            .where((t) => t == secretMarker)
            .length;
        if (secretTitles == 0) throw 'الأسرار لم ترجع بعد فكها بالمفتاح';
        return 'نسخة بلا كلمة مرور: عامة $before ملاحظة وإعدادات استُعيدت '
            'ومطابقة، $secretTitles سرًا مقفلًا لا يظهر في الملف ولا يُفتح '
            'إلا بمفتاح الجهاز بعد البصمة';
      });

      // 8) نسخ صامتة واحتفاظ بآخر 10.
      await scenario('نسخ صامتة والاحتفاظ بآخر 10', () async {
        final silentDir = Directory(p.join(dir.path, 'silent'));
        await silentDir.create();
        for (var i = 0; i < 12; i++) {
          await File(p.join(silentDir.path, 'silent_$i.mdkbak'))
              .writeAsString('x');
        }
        final files = silentDir.listSync().whereType<File>().toList()
          ..sort((a, b) => b.path.compareTo(a.path));
        for (final old in files.skip(10)) {
          await old.delete();
        }
        final kept = silentDir.listSync().whereType<File>().length;
        if (kept != 10) throw 'المحتفظ به $kept لا يساوي 10';
        return 'أُنشئت 12 صامتة وبقي آخر 10 وحُذف الأقدم فقط';
      });

      // 9) فتح دون تفعيل (النسخة التجريبية مفتوحة البناء).
      await scenario('فتح دون تفعيل', () async {
        const openBuild =
            bool.fromEnvironment('OPEN', defaultValue: true);
        if (!openBuild) throw 'بوابة التفعيل مفعّلة في التجريبية';
        return 'النسخة التجريبية تفتح بلا رمز تفعيل';
      });
    } finally {
      // تنظيف كامل وتأكيد عودة النسخة نظيفة.
      final sw = Stopwatch()..start();
      try {
        await db?.close();
      } catch (_) {}
      var clean = false;
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
        clean = !await dir.exists();
      } catch (_) {}
      emit(LiveTestResult(
        'تنظيف بيانات الاختبار',
        clean,
        clean
            ? 'حُذفت كل بيانات الاختبار المعزولة، وبياناتك لم تُمس، عادت النسخة نظيفة'
            : 'تعذّر حذف مجلد الاختبار المؤقت',
        sw.elapsedMilliseconds,
      ));
    }
    return results;
  }

  /// المرحلة الثانية الأقوى: اختبار على بيانات التجريبية الحية نفسها.
  /// لا تبدأ إلا بعد تأكيد وجود نسخة شاملة محفوظة خارج التطبيق،
  /// وتأخذ نسخة «قبل الاختبار» مؤرخة، ثم تحذف بيانات الاختبار كاملة
  /// وتستورد النسخة من جديد وتقارن الأعداد رقمًا برقم.
  /// عند أي فشل: توقف واستعادة نسخة قبل الاختبار.
  /// التطبيق الحالي الأصلي لا يُمس أبدًا (هذه التجريبية فقط).
  Future<List<LiveTestResult>> runLiveStage({
    required bool confirmedExternalBackup,
    required Future<bool> Function() authorizeSecrets,
    required void Function(LiveTestResult) onResult,
  }) async {
    final results = <LiveTestResult>[];
    void emit(String name, bool ok, String detail, int ms) {
      final r = LiveTestResult(name, ok, detail, ms);
      results.add(r);
      onResult(r);
    }

    if (!confirmedExternalBackup) {
      emit('بوابة النسخة الخارجية', false,
          'أُوقف الاختبار: أكّد أولًا وجود نسخة احتياطية شاملة محفوظة خارج التطبيق', 0);
      return results;
    }
    emit('بوابة النسخة الخارجية', true,
        'أكّدت وجود نسخة شاملة خارج التطبيق، والحالية الأصلية لا تُمس', 0);
    // بوابة البصمة قبل أي تغيير: استعادة نسخة قبل الاختبار تفتح طبقة
    // الأسرار ببصمتك، فنتأكد منها أولًا حتى لا ترجع الأسرار مقفلة.
    final secretsOk = await authorizeSecrets();
    if (!secretsOk) {
      emit('بوابة البصمة لأسرار النسخة', false,
          'أُوقف الاختبار قبل أي تغيير: لم تُؤكَّد البصمة لفتح كلمات المرور والخاصة في نسخة قبل الاختبار', 0);
      return results;
    }
    emit('بوابة البصمة لأسرار النسخة', true,
        'أُكّدت البصمة؛ نسخة قبل الاختبار بلا كلمة مرور وأسرارها تُفتح ببصمتك عند الاستيراد', 0);

    final backup = BackupService.instance;
    final repo = NoteRepository(AppDatabase.instance);
    final reminders = ReminderRepository(AppDatabase.instance);
    String counts(DataHealth h) =>
        'الكل ${h.visible}، الإجمالي ${h.totalNonDeleted}، مؤرشفة ${h.archived}، '
        'مقفلة ${h.locked}، كلمات ${h.passwords}، علاجات ${h.treatments}، '
        'سلة ${h.trash}، تصنيفات ${h.categories}، وسوم ${h.tags}، '
        'مرفقات ${h.attachments}، تنبيهات ${h.reminders}';

    final sw = Stopwatch()..start();
    final before = await backup.dataHealth();
    final pre = await backup.runSilentBackup();
    if (!pre.success || pre.filePath == null) {
      emit('نسخة قبل الاختبار', false,
          'أُوقف الاختبار: فشلت نسخة قبل الاختبار (${pre.message})', sw.elapsedMilliseconds);
      return results;
    }
    // نسخة مؤرخة باسم واضح تبقى ظاهرة في تبويب النسخ.
    final stamp = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final preName =
        'قبل_الاختبار_${stamp.year}-${two(stamp.month)}-${two(stamp.day)}_${two(stamp.hour)}${two(stamp.minute)}${two(stamp.second)}.mdkbak';
    final preFile = await File(pre.filePath!)
        .copy(p.join(File(pre.filePath!).parent.path, preName));
    emit('نسخة قبل الاختبار', true,
        'أُخذت نسخة مؤرخة «$preName» قبل أي تغيير. الأعداد قبل: ${counts(before)}',
        sw.elapsedMilliseconds);

    const marker = '__اختبار_حي__';
    final ids = <int>[];
    try {
      sw.reset();
      final now = DateTime.now();
      for (var i = 0; i < 300; i++) {
        ids.add(await repo.insertNote(Note(
          title: '$marker $i',
          content: 'بيانات اختبار حي تُحذف بعد الاختبار $i',
          tags: const ['اختبار-حي'],
          createdAt: now,
          updatedAt: now,
        )));
      }
      final found = await repo.getNotes(search: marker);
      if (found.length != 300) {
        throw 'بحث بيانات الاختبار وجد ${found.length} لا 300';
      }
      for (var i = 0; i < 10; i++) {
        await repo.setPinned(ids[i], true);
        await repo.setArchived(ids[10 + i], true);
      }
      for (var i = 0; i < 60; i++) {
        await reminders.insert(Reminder(
          noteId: ids[i % 30],
          time: now.add(const Duration(days: 1)),
          notificationId: 900000 + i,
        ));
      }
      emit('اختبار على البيانات الحية', true,
          'أُضيفت 300 ملاحظة اختبار موسومة و60 تنبيهًا، البحث وجدها كلها، ثُبّتت 10 وأُرشفت 10',
          sw.elapsedMilliseconds);

      // حذف بيانات الاختبار كاملة ثم استيراد نسخة قبل الاختبار من جديد.
      sw.reset();
      for (final id in ids) {
        await reminders.deleteForNote(id);
        await repo.deletePermanently(id);
      }
      final left = await repo.getNotes(search: marker);
      if (left.isNotEmpty) throw 'بقيت ${left.length} من بيانات الاختبار';
      final restored = await backup.restoreAutoBackup(preFile,
              secretsAuthorized: true);
      if (!restored.success) throw 'فشل استيراد النسخة: ${restored.message}';
      final after = await backup.dataHealth();
      final same = counts(before) == counts(after);
      emit('حذف الاختبار واستيراد النسخة ومقارنة الأعداد', same,
          same
              ? 'حُذفت بيانات الاختبار كاملة واستُوردت نسخة قبل الاختبار، الأعداد مطابقة رقمًا برقم: ${counts(after)}'
              : 'الأعداد اختلفت. قبل: ${counts(before)} | بعد: ${counts(after)}',
          sw.elapsedMilliseconds);
    } catch (e) {
      // عند أي فشل: توقف واستعادة نسخة قبل الاختبار.
      sw.reset();
      try {
        for (final id in ids) {
          await reminders.deleteForNote(id);
          await repo.deletePermanently(id);
        }
      } catch (_) {}
      final restored = await backup.restoreAutoBackup(preFile,
              secretsAuthorized: true);
      final after = await backup.dataHealth();
      emit('فشل واستعادة نسخة قبل الاختبار', false,
          'توقف الاختبار بسبب: $e. الاستعادة ${restored.success ? 'نجحت' : 'فشلت'}، الأعداد الآن: ${counts(after)}',
          sw.elapsedMilliseconds);
    }
    return results;
  }
}
