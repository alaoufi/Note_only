import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_sqlcipher/sqflite.dart' show DatabaseExecutor;

import '../data/database/app_database.dart';
import '../data/database/db_key.dart';
import '../data/models/note.dart';
import '../data/models/reminder.dart';
import '../data/repositories/category_repository.dart';
import '../data/repositories/note_repository.dart';
import '../data/repositories/reminder_repository.dart';
import 'backup_manifest.dart';
import 'backup_settings.dart';
import 'data_health.dart';
import 'encryption_service.dart';
import 'file_service.dart';
import 'two_layer_backup.dart';
import 'vault_service.dart';

export 'backup_manifest.dart' show BackupManifest;
export 'data_health.dart' show DataHealth, BackupFreshness, backupFreshness;
export 'backup_settings.dart' show sanitizeBackupFileName;

/// نتيجة عملية النسخ الاحتياطي.
class BackupResult {
  final bool success;
  final String message;
  final String? filePath;
  const BackupResult(this.success, this.message, {this.filePath});
}

/// إنشاء/استعادة نسخة احتياطية محلية مشفّرة.
///
/// النسخة عبارة عن ملف ZIP (قاعدة البيانات + كل المرفقات) مشفّر بـ AES-256،
/// يُحفظ في ملفات الجهاز التي يختارها المستخدم. تعمل بالكامل دون إنترنت.
class BackupService {
  BackupService._();
  static final BackupService instance = BackupService._();

  static const _ext = 'mdkbak';

  // مفاتيح حفظ وقت آخر عملية لكل وجهة.
  static const _kLastLocal = 'last_backup_local';
  static const _kLastShare = 'last_backup_share';
  static const _kLastRestore = 'last_restore';

  // ---- إعدادات النسخ الاحتياطي التلقائي ----
  static const _kAutoEnabled = 'auto_backup_enabled';
  static const _kAutoIntervalDays = 'auto_backup_interval_days';
  static const _kAutoKeep = 'auto_backup_keep';
  static const _kLastAuto = 'last_auto_backup';
  static const _kAutoDir = 'auto_backup_dir'; // مجلّد مخصّص يختاره المستخدم
  // علامة تفعيل النسخ التلقائي افتراضيًا عند أول تشغيل (مرّة واحدة فقط).
  static const _kBootstrapped = 'auto_backup_bootstrapped';
  // كلمة مرور النسخ التلقائي تُحفظ في التخزين الآمن (Keystore) حتى تعمل
  // النسخة دون تدخّل المستخدم.
  static const _kAutoPwd = 'auto_backup_password';

  final _secure = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  Future<void> _stamp(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(key, DateTime.now().millisecondsSinceEpoch);
  }

  Future<DateTime?> _readStamp(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final ms = prefs.getInt(key);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<DateTime?> lastLocalBackup() => _readStamp(_kLastLocal);
  Future<DateTime?> lastShareBackup() => _readStamp(_kLastShare);
  Future<DateTime?> lastRestore() => _readStamp(_kLastRestore);
  Future<DateTime?> lastAutoBackup() => _readStamp(_kLastAuto);

  // ---- تذكير النسخة الخارجية (سحابة/ملف) قبل التحديثات ----
  static const _kExtReminderSnooze = 'ext_backup_reminder_snooze';

  /// آخر نسخة **خارجية** (حفظ محلي بمنتقي الملفات أو مشاركة سحابية) — الأحدث
  /// بينهما. النسخة الخارجية وحدها تنجو من إلغاء التثبيت/فقدان الجهاز.
  Future<DateTime?> lastExternalBackup() async {
    final a = await lastLocalBackup();
    final b = await lastShareBackup();
    if (a == null) return b;
    if (b == null) return a;
    return a.isAfter(b) ? a : b;
  }

  /// هل نُذكّر المستخدم بأخذ نسخة خارجية؟ (لم يأخذ نسخة خارجية منذ ≥ 7 أيام،
  /// ولم يؤجّل التذكير مؤخّرًا).
  Future<bool> needsExternalBackupReminder() async {
    final prefs = await SharedPreferences.getInstance();
    final snoozeMs = prefs.getInt(_kExtReminderSnooze);
    if (snoozeMs != null &&
        DateTime.now().isBefore(DateTime.fromMillisecondsSinceEpoch(snoozeMs))) {
      return false;
    }
    final last = await lastExternalBackup();
    if (last == null) return true;
    return DateTime.now().difference(last) >= const Duration(days: 7);
  }

  /// يؤجّل تذكير النسخة الخارجية [days] يومًا (افتراضي 3).
  Future<void> snoozeExternalBackupReminder({int days = 3}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kExtReminderSnooze,
        DateTime.now().add(Duration(days: days)).millisecondsSinceEpoch);
  }

  // ---- قراءة/ضبط إعدادات النسخ التلقائي ----

  Future<bool> autoBackupEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kAutoEnabled) ?? false;
  }

  /// الفاصل الزمني بين النسخ التلقائية بالأيام (1 = يومي، 7 = أسبوعي).
  Future<int> autoBackupIntervalDays() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_kAutoIntervalDays) ?? 1;
  }

  /// عدد النسخ التلقائية المحفوظة قبل حذف الأقدم.
  Future<int> autoBackupKeep() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_kAutoKeep) ?? 5;
  }

  Future<void> setAutoBackupEnabled(bool v) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAutoEnabled, v);
  }

  Future<void> setAutoBackupIntervalDays(int days) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kAutoIntervalDays, days);
  }

  Future<void> setAutoBackupKeep(int n) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kAutoKeep, n);
  }

  Future<void> setAutoBackupPassword(String password) async {
    await _secure.write(key: _kAutoPwd, value: password);
  }

  Future<bool> hasAutoBackupPassword() async {
    final v = await _secure.read(key: _kAutoPwd);
    return v != null && v.isNotEmpty;
  }

  // ---- مفتاح أسرار النسخة ذات الطبقتين (مفتاح جهاز لا يُحفظ مع الملف) ----
  static const _kSecretsKey = 'backup_secrets_key_v2';

  /// مفتاح طبقة الأسرار: عشوائي 32 بايت في تخزين الجهاز الآمن، يُنشأ عند
  /// أول نسخة. لا يُكتب في ملف النسخة أبدًا، ولا تُفتح الأسرار إلا بعد
  /// بصمة المستخدم/رمز جهازه على هذا الجهاز.
  Future<Uint8List> _secretsKey() async {
    final existing = await _secure.read(key: _kSecretsKey);
    if (existing != null && existing.isNotEmpty) {
      final bytes = base64Decode(existing);
      if (bytes.length == 32) return Uint8List.fromList(bytes);
    }
    final rnd = Random.secure();
    final fresh = Uint8List.fromList(
        List.generate(32, (_) => rnd.nextInt(256)));
    await _secure.write(key: _kSecretsKey, value: base64Encode(fresh));
    return fresh;
  }

  /// هل يوجد مفتاح أسرار على هذا الجهاز؟ (لا ينشئ واحدًا جديدًا)
  Future<bool> hasSecretsKey() async {
    final v = await _secure.read(key: _kSecretsKey);
    return v != null && v.isNotEmpty;
  }

  /// المجلّد المخصّص الذي اختاره المستخدم لحفظ النسخ (أو null = الافتراضي الداخلي).
  Future<String?> autoBackupCustomDir() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString(_kAutoDir);
    return (v == null || v.isEmpty) ? null : v;
  }

  /// يضبط مجلّد الحفظ بعد اختبار قابليته للكتابة. يعيد true عند النجاح.
  Future<bool> setAutoBackupCustomDir(String path) async {
    try {
      final d = Directory(path);
      if (!await d.exists()) await d.create(recursive: true);
      final test = File(p.join(path, '.write_test'));
      await test.writeAsString('ok', flush: true);
      await test.delete();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kAutoDir, path);
      return true;
    } catch (_) {
      return false; // غير قابل للكتابة على هذا النظام (مثلًا قيود التخزين).
    }
  }

  /// يعيد مجلّد الحفظ إلى الداخلي الافتراضي.
  Future<void> clearAutoBackupCustomDir() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kAutoDir);
  }

  /// مجلّد النسخ التلقائية: المخصّص إن وُجد وكان قابلًا للكتابة، وإلا الداخلي.
  Future<Directory> autoBackupDir() async {
    final custom = await autoBackupCustomDir();
    if (custom != null) {
      try {
        final d = Directory(custom);
        if (!await d.exists()) await d.create(recursive: true);
        return d;
      } catch (_) {/* تعذّر — نرجع للداخلي */}
    }
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(base.path, 'auto_backups'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// قائمة ملفات النسخ التلقائية (الأحدث أولًا حسب وقت التعديل).
  Future<List<File>> listAutoBackups() async {
    final dir = await autoBackupDir();
    if (!await dir.exists()) return [];
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.$_ext'))
        .toList();
    files.sort((a, b) =>
        b.statSync().modified.compareTo(a.statSync().modified));
    return files;
  }

  /// تفعيل النسخة اليومية التلقائية بضغطة واحدة: يضبط الفترة يومًا، ويولّد كلمة
  /// مرور عشوائية تُحفظ بأمان (تُستخدم تلقائيًا عند الاستعادة الداخلية)، ثم ينشئ
  /// نسخة فورًا. لا يحتاج المستخدم لإدخال أي شيء.
  Future<void> enableDailyAutoBackup() async {
    await setAutoBackupIntervalDays(1);
    // النسخ بلا كلمة مرور نهائيًا (طبقتان)؛ لا حاجة لأي كلمة سر.
    await setAutoBackupEnabled(true);
    await runAutoBackup(); // نسخة فورية أولى.
  }

  /// يُفعّل النسخ الاحتياطي اليومي التلقائي **افتراضيًا عند أول تشغيل** (مرّة
  /// واحدة فقط) ليضمن وجود نسخة قابلة للاستعادة دائمًا — شبكة أمان ضدّ فقدان
  /// الملاحظات. لا يتطلّب أي تدخّل من المستخدم (كلمة مرور عشوائية محفوظة بأمان)،
  /// ويحترم قراره لاحقًا: إن أوقفه يدويًا لا نُعيد تفعيله.
  Future<void> ensureDefaultAutoBackup() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_kBootstrapped) ?? false) return;
    await prefs.setBool(_kBootstrapped, true);
    try {
      await enableDailyAutoBackup();
    } catch (_) {/* لا يجب أن يُعطّل الإقلاع */}
  }

  /// أحدث نسخة تلقائية محفوظة (أو null إن لم توجد).
  Future<File?> latestAutoBackup() async {
    final files = await listAutoBackups(); // الأحدث أولًا
    return files.isEmpty ? null : files.first;
  }

  /// ينشئ نسخة تلقائية الآن في **خانة يوم الأسبوع الحالي**: نسخة كل يوم تستبدل
  /// نسخة نفس اليوم من الأسبوع الماضي ⇒ 7 نسخ دائمة دوريّة (واحدة لكل يوم).
  Future<BackupResult> runAutoBackup() async {
    try {
      // حارس ضدّ فقدان البيانات: لا نكتب نسخة فارغة فوق نسخة جيدة. إن لم توجد
      // أي ملاحظة حالية بينما توجد نسخة سابقة، نتخطّى (نحفظ نسخك القديمة).
      final db = await AppDatabase.instance.database;
      final rows = await db
          .rawQuery('SELECT COUNT(*) AS c FROM notes WHERE is_deleted = 0');
      final liveCount = (rows.first['c'] as int?) ?? 0;
      if (liveCount == 0) {
        // لا ملاحظات لحفظها ⇒ لا نُنشئ نسخة (يحمي نسخك السابقة، ويتفادى عملًا
        // ثقيلًا بلا فائدة عند أوّل تشغيل قبل إضافة أي ملاحظة).
        return const BackupResult(
            false, 'تُخطّي النسخ التلقائي: لا ملاحظات لحفظها');
      }

      final encrypted = await _buildTwoLayer(kind: 'auto');
      // تحقّق من سلامة النسخة قبل كتابتها (حتى لا تُستبدل نسخة سليمة بأخرى تالفة).
      if (!await _verifyBackupBytes(encrypted)) {
        return const BackupResult(false, 'فشل التحقّق من سلامة النسخة التلقائية');
      }
      final dir = await autoBackupDir();
      // خانة ثابتة لكل يوم من الأسبوع (1=الإثنين .. 7=الأحد) — تُستبدل أسبوعيًّا.
      final file = File(p.join(dir.path, 'auto_w${DateTime.now().weekday}.$_ext'));
      await file.writeAsBytes(encrypted, flush: true);
      await _stamp(_kLastAuto);
      return BackupResult(true, 'تم إنشاء نسخة تلقائية', filePath: file.path);
    } catch (e) {
      return BackupResult(false, 'فشل النسخ التلقائي: $e');
    }
  }

  /// يُستدعى عند إقلاع التطبيق: ينفّذ نسخة تلقائية إن حان موعدها فقط.
  Future<void> maybeRunAutoBackup() async {
    if (!await autoBackupEnabled()) return;
    final last = await lastAutoBackup();
    if (last != null) {
      final intervalDays = await autoBackupIntervalDays();
      final due = last.add(Duration(days: intervalDays));
      if (DateTime.now().isBefore(due)) return; // لم يحن الموعد بعد
    }
    await runAutoBackup();
  }

  // ===== نسخة صامتة بعد أي تعديل (مواصفة المستخدم) =====
  Timer? _silentTimer;
  bool _silentRunning = false;

  /// يجدول نسخة صامتة بعد مهلة قصيرة من آخر تعديل (تجميع التعديلات
  /// المتتالية في نسخة واحدة) — دون أي حوارات. تظهر في تبويب النسخ
  /// بتاريخها ووسمها وأعدادها، ويُحتفظ بآخر 10 صامتة فقط.
  void scheduleSilentBackup() {
    _silentTimer?.cancel();
    _silentTimer = Timer(const Duration(seconds: 20), () {
      runSilentBackup();
    });
  }

  Future<BackupResult> runSilentBackup() async {
    if (_silentRunning) {
      return const BackupResult(false, 'نسخة صامتة جارية');
    }
    _silentRunning = true;
    try {
      final db = await AppDatabase.instance.database;
      final rows = await db
          .rawQuery('SELECT COUNT(*) AS c FROM notes WHERE is_deleted = 0');
      if (((rows.first['c'] as int?) ?? 0) == 0) {
        return const BackupResult(false, 'لا ملاحظات — تُخطّي الصامتة');
      }
      final encrypted = await _buildTwoLayer(kind: 'silent');
      if (!await _verifyBackupBytes(encrypted)) {
        return const BackupResult(false, 'فشل التحقق من النسخة الصامتة');
      }
      final dir = await autoBackupDir();
      final stamp =
          DateFormat('yyyy-MM-dd_HHmmss').format(DateTime.now());
      final file = File(p.join(dir.path, 'silent_$stamp.$_ext'));
      await file.writeAsBytes(encrypted, flush: true);
      await _stamp(_kLastAuto);
      // الاحتفاظ بآخر 10 صامتة وحذف الأقدم (الصامتة فقط، لا غيرها).
      final silent = dir
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).startsWith('silent_'))
          .toList()
        ..sort((a, b) =>
            b.statSync().modified.compareTo(a.statSync().modified));
      for (final old in silent.skip(kSilentBackupKeep)) {
        try {
          await old.delete();
        } catch (_) {}
      }
      return BackupResult(true, 'تمت النسخة الصامتة', filePath: file.path);
    } catch (e) {
      return BackupResult(false, 'فشلت النسخة الصامتة: $e');
    } finally {
      _silentRunning = false;
    }
  }

  // ===== نسخة موازية واحدة (إضافة، لا تلغي الدورية ولا اليدوية) =====
  /// اسم ملف النسخة الموازية الثابت: ملف واحد يُكتب فوق نفسه بعد كل
  /// حفظ، فلا تراكم. لا يمسّ الدورية ولا الصامتة ولا اليدوية ولا
  /// «قبل الاستعادة».
  static const parallelFileName = 'parallel.mdkbak';
  Timer? _parallelTimer;
  bool _parallelRunning = false;
  bool _parallelPending = false;

  /// يجدول تحديث النسخة الموازية بعد مهلة قصيرة من آخر حفظ (تجميع
  /// الحفظ المتتالي أثناء الكتابة في تحديث واحد) — دون حوارات.
  void scheduleParallelBackup() {
    _parallelTimer?.cancel();
    _parallelTimer = Timer(const Duration(seconds: 5), () {
      runParallelBackup();
    });
  }

  Future<BackupResult> runParallelBackup() async {
    if (_parallelRunning) {
      _parallelPending = true; // حفظ جديد أثناء الكتابة: حدّث مرة أخرى بعدها
      return const BackupResult(false, 'نسخة موازية جارية');
    }
    _parallelRunning = true;
    try {
      final db = await AppDatabase.instance.database;
      final rows = await db
          .rawQuery('SELECT COUNT(*) AS c FROM notes WHERE is_deleted = 0');
      if (((rows.first['c'] as int?) ?? 0) == 0) {
        return const BackupResult(false, 'لا ملاحظات — تُخطّي الموازية');
      }
      final encrypted = await _buildTwoLayer(kind: 'parallel');
      if (!await _verifyBackupBytes(encrypted)) {
        return const BackupResult(false, 'فشل التحقق من النسخة الموازية');
      }
      final dir = await autoBackupDir();
      // كتابة ذرّية فوق نفس الملف: مؤقت ثم إعادة تسمية، فلا نسخة ناقصة
      // لو انقطعت الكتابة، ولا ملفات متراكمة.
      final tmp = File(p.join(dir.path, '$parallelFileName.tmp'));
      await tmp.writeAsBytes(encrypted, flush: true);
      await tmp.rename(p.join(dir.path, parallelFileName));
      return BackupResult(true, 'تم تحديث النسخة الموازية',
          filePath: p.join(dir.path, parallelFileName));
    } catch (e) {
      return BackupResult(false, 'فشلت النسخة الموازية: $e');
    } finally {
      _parallelRunning = false;
      if (_parallelPending) {
        _parallelPending = false;
        scheduleParallelBackup();
      }
    }
  }

  /// استعادة من نسخة تلقائية/صامتة محدّدة. الجديدة ذات طبقتين بلا كلمة
  /// مرور (الأسرار بعد بصمة: [secretsAuthorized])، والقديمة بكلمة
  /// مرور النسخ التلقائي الداخلية.
  Future<BackupResult> restoreAutoBackup(File file,
      {bool secretsAuthorized = false}) async {
    try {
      final bytes = await file.readAsBytes();
      await _safetySnapshotBeforeRestore();
      if (parseTwoLayerZip(stripManifestHeader(bytes)) != null) {
        return _restoreTwoLayer(bytes,
            secretsAuthorized: secretsAuthorized);
      }
      final pwd = await _secure.read(key: _kAutoPwd);
      if (pwd == null || pwd.isEmpty) {
        return const BackupResult(
            false, 'نسخة قديمة ولا توجد كلمة مرورها الداخلية');
      }
      return _restoreFromBytes(bytes, pwd);
    } catch (e) {
      return BackupResult(false, 'فشل الاستعادة: $e');
    }
  }

  // ===== شبكة أمان الاستعادة: لقطة تلقائية قبل أي استعادة، مع تراجع بضغطة. =====
  static const _safetyName = 'pre_restore';

  /// يحفظ الحالة الحالية (قبل الاستعادة) في ملفّ داخليّ مشفّر بمفتاح القاعدة —
  /// كي يستطيع المستخدم **التراجع** لو استعاد نسخةً خاطئة. لا يُعطّل الاستعادة.
  Future<void> _safetySnapshotBeforeRestore() async {
    try {
      final encrypted = await _buildTwoLayer(kind: 'pre-restore');
      final dir = await autoBackupDir();
      // نسخة باسم يوضح الوقت وأنها قبل الاستعادة (تظهر في قائمة النسخ).
      final stamp = DateFormat('yyyy-MM-dd_HHmmss').format(DateTime.now());
      await File(p.join(dir.path, 'قبل_الاستعادة_$stamp.$_ext'))
          .writeAsBytes(encrypted, flush: true);
      // ونسخة ثابتة الاسم لزر التراجع الفوري.
      final file = File(p.join(dir.path, '$_safetyName.$_ext'));
      await file.writeAsBytes(encrypted, flush: true);
    } catch (_) {
      // لقطة الأمان ليست حرجة؛ لا نمنع الاستعادة إن فشلت.
    }
  }

  /// كلمة مرور نسخ «قبل الاستعادة» الداخلية (مفتاح قاعدة الجهاز).
  Future<String> preRestorePassword() =>
      DbKeyManager.instance.getOrCreateKey();

  Future<bool> hasPreRestoreSnapshot() async {
    try {
      final dir = await autoBackupDir();
      return File(p.join(dir.path, '$_safetyName.$_ext')).exists();
    } catch (_) {
      return false;
    }
  }

  /// يتراجع عن آخر استعادة بإرجاع لقطة ما-قبل-الاستعادة (لا يأخذ لقطة جديدة).
  Future<BackupResult> undoLastRestore(
      {bool secretsAuthorized = false}) async {
    try {
      final dir = await autoBackupDir();
      final file = File(p.join(dir.path, '$_safetyName.$_ext'));
      if (!await file.exists()) {
        return const BackupResult(false, 'لا توجد لقطة قبل الاستعادة');
      }
      final bytes = await file.readAsBytes();
      if (parseTwoLayerZip(stripManifestHeader(bytes)) != null) {
        return _restoreTwoLayer(bytes,
            secretsAuthorized: secretsAuthorized);
      }
      // لقطة قديمة مشفّرة بمفتاح قاعدة الجهاز.
      final pwd = await DbKeyManager.instance.getOrCreateKey();
      return _restoreFromBytes(bytes, pwd);
    } catch (e) {
      return BackupResult(false, 'تعذّر التراجع: $e');
    }
  }


  /// أعداد البيانات الحالية (للوَسم والمقارنة قبل الاستعادة).
  Future<BackupManifest> currentManifest({String kind = 'manual'}) async {
    var notes = 0, cats = 0, tags = 0, atts = 0;
    try {
      final db = await AppDatabase.instance.database;
      Future<int> count(String sql) async {
        final rows = await db.rawQuery(sql);
        return (rows.first.values.first as num?)?.toInt() ?? 0;
      }
      notes = await count('SELECT COUNT(*) FROM notes WHERE is_deleted = 0');
      cats = await count('SELECT COUNT(*) FROM categories');
      tags = await count('SELECT COUNT(*) FROM tags');
    } catch (_) {/* الأعداد للعرض فقط؛ لا تُعطّل النسخ */}
    try {
      final attDir = await FileService.instance.attachmentsDir();
      if (await attDir.exists()) {
        atts = attDir.listSync().whereType<File>().length;
      }
    } catch (_) {}
    return BackupManifest(
      createdAt: DateTime.now(),
      notes: notes,
      categories: cats,
      tags: tags,
      attachments: atts,
      kind: kind,
    );
  }

  /// أعداد كل وعاء بتعريفات قوائمه نفسها + مطابقة «الكل» بالإجمالي.
  Future<DataHealth> dataHealth() async {
    final db = await AppDatabase.instance.database;
    Future<int> count(String sql, [List<Object?> args = const []]) async {
      final rows = await db.rawQuery(sql, args);
      return (rows.first.values.first as num?)?.toInt() ?? 0;
    }

    const pw = 'password', tr = 'treatment';
    final visible = await count(
        "SELECT COUNT(*) FROM notes WHERE is_deleted=0 AND is_archived=0 "
        "AND is_locked=0 AND type NOT IN (?,?)", [pw, tr]);
    final total =
        await count('SELECT COUNT(*) FROM notes WHERE is_deleted=0');
    // تقسيم غير الظاهرة بلا تداخل (أولوية: مؤرشفة، كلمات، علاجات، مقفلة).
    final hArch = await count(
        'SELECT COUNT(*) FROM notes WHERE is_deleted=0 AND is_archived=1');
    final hPw = await count(
        "SELECT COUNT(*) FROM notes WHERE is_deleted=0 AND is_archived=0 "
        "AND type=?", [pw]);
    final hTr = await count(
        "SELECT COUNT(*) FROM notes WHERE is_deleted=0 AND is_archived=0 "
        "AND type=?", [tr]);
    final hLocked = await count(
        "SELECT COUNT(*) FROM notes WHERE is_deleted=0 AND is_archived=0 "
        "AND is_locked=1 AND type NOT IN (?,?)", [pw, tr]);
    var atts = 0;
    try {
      final attDir = await FileService.instance.attachmentsDir();
      if (await attDir.exists()) {
        atts = attDir.listSync().whereType<File>().length;
      }
    } catch (_) {}
    return DataHealth(
      visible: visible,
      totalNonDeleted: total,
      hiddenArchived: hArch,
      hiddenPasswords: hPw,
      hiddenTreatments: hTr,
      hiddenLocked: hLocked,
      archived: hArch,
      locked: await count(
          "SELECT COUNT(*) FROM notes WHERE is_locked=1 AND is_deleted=0 "
          "AND is_archived=0 AND type != ?", [pw]),
      passwords: await count(
          "SELECT COUNT(*) FROM notes WHERE type=? AND is_deleted=0", [pw]),
      treatments: await count(
          "SELECT COUNT(*) FROM notes WHERE type=? AND is_deleted=0", [tr]),
      trash: await count('SELECT COUNT(*) FROM notes WHERE is_deleted=1'),
      categories: await count('SELECT COUNT(*) FROM categories'),
      tags: await count('SELECT COUNT(*) FROM tags'),
      attachments: atts,
      reminders: await count('SELECT COUNT(*) FROM reminders'),
      activeReminders:
          await count('SELECT COUNT(*) FROM reminders WHERE is_active=1'),
    );
  }

  /// أحدث نسخة معروفة (خارجية أو تلقائية أو ملف موجود) لتنبيه القدم/الفقد.
  Future<DateTime?> latestKnownBackupDate() async {
    final dates = <DateTime?>[
      await lastExternalBackup(),
      await lastAutoBackup(),
    ];
    try {
      final known = await listKnownBackups();
      if (known.isNotEmpty) dates.add(known.first.date);
    } catch (_) {}
    final live = dates.whereType<DateTime>().toList();
    if (live.isEmpty) return null;
    return live.reduce((a, b) => a.isAfter(b) ? a : b);
  }

  /// يقرأ وسم نسخة من بايتاتها دون فك تشفير (null للنسخ القديمة بلا وسم).
  BackupManifest? readManifest(List<int> bytes) =>
      readManifestHeader(bytes);

  /// نسخة معروفة في مجلد النسخ: ملفها ووسمها الداخلي إن وُجد.
  Future<List<({File file, BackupManifest? manifest, DateTime date})>>
      listKnownBackups() async {
    final dir = await autoBackupDir();
    if (!await dir.exists()) return [];
    final out = <({File file, BackupManifest? manifest, DateTime date})>[];
    for (final e in dir.listSync().whereType<File>()) {
      if (!e.path.endsWith('.$_ext')) continue;
      if (p.basename(e.path) == '$_safetyName.$_ext') continue; // للتراجع الفوري فقط
      BackupManifest? m;
      try {
        final raf = await e.open();
        final head = await raf.read(8192);
        await raf.close();
        m = readManifestHeader(head);
      } catch (_) {}
      out.add((
        file: e,
        manifest: m,
        date: m?.createdAt ?? e.statSync().modified,
      ));
    }
    out.sort((a, b) => b.date.compareTo(a.date));
    return out;
  }

  /// فحص نسخة قبل الاستعادة: يتحقق من كلمة المرور ويعيد وسمها
  /// (من الترويسة، أو من داخل الأرشيف، أو null لنسخة قديمة بلا وسم)
  /// دون أي تعديل على البيانات الحالية.
  /// تقرير فحص كامل (أداة تحقق خارجية بلا لمس البيانات): سلامة فك
  /// التشفير، الوسم، وجود القاعدة ومفتاحي القاعدة والخزنة والإعدادات.
  Future<
      ({
        bool ok,
        bool decryptOk,
        bool hasDb,
        bool hasDbKey,
        bool hasVaultKey,
        bool hasSettings,
        BackupManifest? manifest,
        int attachments,
        bool twoLayer,
        bool hasSecrets,
        bool needsLegacyPassword
      })> inspectBackup(Uint8List bytes, {String? legacyPassword}) async {
    BackupManifest? header = readManifestHeader(bytes);
    final stripped = stripManifestHeader(bytes);
    // نسخة جديدة ذات طبقتين: العامة تُفحص بلا كلمة مرور ولا بصمة.
    final two = parseTwoLayerZip(stripped);
    if (two != null) {
      return (
        ok: two.tables.containsKey('notes'),
        decryptOk: true,
        hasDb: two.tables.containsKey('notes'),
        hasDbKey: false, // بالتصميم: لا مفاتيح داخل الملف
        hasVaultKey: two.hasSecrets, // مفتاح الخزنة داخل طبقة الأسرار المشفرة
        hasSettings: two.settings != null,
        manifest: two.manifest ?? header,
        attachments: two.publicAttachments.length,
        twoLayer: true,
        hasSecrets: two.hasSecrets,
        needsLegacyPassword: false
      );
    }
    // نسخة قديمة مشفّرة بكلمة مرور: تبقى قابلة للقراءة بكلمة مرورها.
    if (legacyPassword == null || legacyPassword.isEmpty) {
      return (
        ok: false,
        decryptOk: false,
        hasDb: false,
        hasDbKey: false,
        hasVaultKey: false,
        hasSettings: false,
        manifest: header,
        attachments: 0,
        twoLayer: false,
        hasSecrets: false,
        needsLegacyPassword: true
      );
    }
    try {
      final zipped = await EncryptionService.instance
          .decryptBytesAsync(stripped, legacyPassword);
      final archive = ZipDecoder().decodeBytes(zipped);
      var hasDb = false, hasDbKey = false, hasVaultKey = false;
      var hasSettings = false;
      var atts = 0;
      BackupManifest? m = header;
      for (final f in archive) {
        if (!f.isFile) continue;
        switch (f.name) {
          case 'database.db':
            hasDb = (f.content as List<int>).length > 16;
          case 'dbkey.txt':
            hasDbKey = (f.content as List<int>).isNotEmpty;
          case 'vaultkey.txt':
            hasVaultKey = (f.content as List<int>).isNotEmpty;
          case 'settings.json':
            hasSettings = true;
          case 'manifest.json':
            m ??= BackupManifest.fromJson(
                jsonDecode(utf8.decode(f.content as List<int>)));
          default:
            if (f.name.startsWith('attachments/')) atts++;
        }
      }
      return (
        ok: hasDb,
        decryptOk: true,
        hasDb: hasDb,
        hasDbKey: hasDbKey,
        hasVaultKey: hasVaultKey,
        hasSettings: hasSettings,
        manifest: m,
        attachments: atts,
        twoLayer: false,
        hasSecrets: hasVaultKey,
        needsLegacyPassword: false
      );
    } catch (_) {
      return (
        ok: false,
        decryptOk: false,
        hasDb: false,
        hasDbKey: false,
        hasVaultKey: false,
        hasSettings: false,
        manifest: header,
        attachments: 0,
        twoLayer: false,
        hasSecrets: false,
        needsLegacyPassword: false
      );
    }
  }

  /// استعادة من بايتات نسخة بعد موافقة المستخدم على المقارنة:
  /// يأخذ أولًا نسخة «قبل الاستعادة» مؤرخة من الحالية، ثم يستعيد.
  Future<BackupResult> restoreBackupBytes(Uint8List bytes,
      {String? legacyPassword, bool secretsAuthorized = false}) async {
    await _safetySnapshotBeforeRestore();
    if (parseTwoLayerZip(stripManifestHeader(bytes)) != null) {
      return _restoreTwoLayer(bytes, secretsAuthorized: secretsAuthorized);
    }
    if (legacyPassword == null || legacyPassword.isEmpty) {
      return const BackupResult(
          false, 'هذه نسخة قديمة تحتاج كلمة مرورها للاستعادة');
    }
    return _restoreFromBytes(bytes, legacyPassword);
  }

  /// إنشاء نسخة احتياطية ذات طبقتين بلا كلمة مرور وحفظها عبر منتقي الملفات.
  Future<BackupResult> exportBackup({String? fileName}) async {
    try {
      final encrypted = await _buildTwoLayer(kind: 'manual');

      // تحقّق فوريّ من سلامة النسخة قبل إعلان النجاح.
      if (!await _verifyBackupBytes(encrypted)) {
        return const BackupResult(false, 'فشل التحقّق من سلامة النسخة');
      }

      final stamp = DateFormat('yyyy-MM-dd_HHmm').format(DateTime.now());
      final name = sanitizeBackupFileName(
          fileName ?? '', 'Mulahazat_$stamp');

      final tmpDir = await getTemporaryDirectory();
      final tmpPath = p.join(tmpDir.path, name);
      await File(tmpPath).writeAsBytes(encrypted, flush: true);

      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'حفظ النسخة الاحتياطية (اختر الاسم والمكان)',
        fileName: name,
        bytes: encrypted,
      );

      await _stamp(_kLastLocal);
      return BackupResult(
        true,
        'تم إنشاء النسخة الاحتياطية والتحقّق من سلامتها ✓',
        filePath: savedPath ?? tmpPath,
      );
    } catch (e) {
      return BackupResult(false, 'فشل التصدير: $e');
    }
  }

  /// تصدير الملاحظات (مع التصنيفات والوسوم) إلى ملفّ **JSON** مقروء وقابل للنقل
  /// — غير مشفّر، لمشاركته أو الاحتفاظ به أو نقله لتطبيق آخر. لا يشمل المرفقات.
  Future<BackupResult> exportNotesJson() async {
    try {
      final repo = NoteRepository(AppDatabase.instance);
      final catRepo = CategoryRepository(AppDatabase.instance);
      final notes =
          (await repo.getEverything()).where((n) => !n.isDeleted).toList();
      final cats = await catRepo.getAll();
      // التنبيهات المستقلّة فقط (المرتبطة بملاحظة تُستعاد مع نسختها الكاملة).
      final reminders =
          (await ReminderRepository(AppDatabase.instance).getAll())
              .where((r) => r.isStandalone)
              .toList();
      final data = <String, dynamic>{
        'app': 'Mulahazat',
        'type': 'notes-json',
        'version': 1,
        'exportedAt': DateTime.now().toIso8601String(),
        'categories': cats.map((c) => c.toMap()).toList(),
        'notes': notes.map((n) {
          final m = Map<String, dynamic>.from(n.toMap());
          m['tags'] = n.tags;
          return m;
        }).toList(),
        'reminders': reminders.map((r) => r.toMap()).toList(),
      };
      final jsonStr = const JsonEncoder.withIndent('  ').convert(data);
      final bytes = Uint8List.fromList(utf8.encode(jsonStr));
      final stamp = DateFormat('yyyy-MM-dd_HHmm').format(DateTime.now());
      final fileName = 'Mulahazat_$stamp.json';
      final saved = await FilePicker.platform.saveFile(
        dialogTitle: 'حفظ ملف JSON',
        fileName: fileName,
        bytes: bytes,
      );
      if (saved == null) {
        // المستخدم ألغى الحفظ (على بعض الأجهزة يُكتفى بالبايتات أعلاه).
        final tmp = p.join((await getTemporaryDirectory()).path, fileName);
        await File(tmp).writeAsBytes(bytes, flush: true);
        return BackupResult(true, 'تم التصدير (${notes.length})', filePath: tmp);
      }
      return BackupResult(true, 'تم تصدير ${notes.length} ملاحظة',
          filePath: saved);
    } catch (e) {
      return BackupResult(false, 'فشل التصدير: $e');
    }
  }

  /// استيراد ملاحظات من ملفّ JSON (يدمج بلا حذف): يتخطّى المكرّر حسب المعرّف
  /// الفريد uuid، ويعيد ربط التصنيفات بالاسم. يعيد عدد الملاحظات المضافة.
  Future<BackupResult> importNotesJson() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        dialogTitle: 'اختر ملف JSON',
        type: FileType.any,
      );
      final path = picked?.files.single.path;
      if (path == null) return const BackupResult(false, 'لم يتم اختيار ملف');

      final raw = await File(path).readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['notes'] is! List) {
        return const BackupResult(false, 'الملف ليس بصيغة JSON صحيحة');
      }

      final repo = NoteRepository(AppDatabase.instance);
      final catRepo = CategoryRepository(AppDatabase.instance);

      // إعادة ربط التصنيفات بالاسم (معرّف قديم ⇒ معرّف جديد).
      final catMap = <int, int>{};
      for (final c in (decoded['categories'] as List? ?? const [])) {
        if (c is! Map) continue;
        final oldId = c['id'] as int?;
        final name = (c['name'] as String?)?.trim();
        if (name == null || name.isEmpty) continue;
        final newId = await catRepo.ensureByName(name,
            color: c['color'] as int? ?? 0xFF9E9E9E,
            iconCode: c['icon_code'] as int? ?? 0xe148);
        if (oldId != null) catMap[oldId] = newId;
      }

      // المعرّفات الفريدة الموجودة (لتفادي التكرار).
      final existing = (await repo.getEverything())
          .map((n) => n.uuid)
          .where((u) => u.isNotEmpty)
          .toSet();

      var added = 0;
      for (final raw in (decoded['notes'] as List)) {
        if (raw is! Map) continue;
        final m = Map<String, dynamic>.from(raw);
        final uuid = m['uuid'] as String?;
        if (uuid != null && uuid.isNotEmpty && existing.contains(uuid)) {
          continue; // مكرّرة ⇒ تخطٍّ.
        }
        m.remove('id');
        final oldCat = m['category_id'] as int?;
        m['category_id'] = oldCat == null ? null : catMap[oldCat];
        final tags = (m.remove('tags') as List?)?.cast<String>() ?? const [];
        await repo.insertNote(Note.fromMap(m, tags: tags));
        if (uuid != null) existing.add(uuid);
        added++;
      }

      // التنبيهات المستقلّة: تُضاف بمعرّف إشعار جديد، مع تخطّي المتطابق.
      var addedReminders = 0;
      final remList = decoded['reminders'];
      if (remList is List) {
        final remRepo = ReminderRepository(AppDatabase.instance);
        final existR = await remRepo.getAll();
        String key(Reminder r) =>
            '${r.title}|${r.time.millisecondsSinceEpoch}|${r.repeat.index}|${r.intervalDays}';
        final existKeys =
            existR.where((r) => r.isStandalone).map(key).toSet();
        var maxNid = existR.fold<int>(
            1000, (mx, r) => r.notificationId > mx ? r.notificationId : mx);
        for (final raw in remList) {
          if (raw is! Map) continue;
          final m = Map<String, dynamic>.from(raw);
          if (m['note_id'] != null) continue; // المستقلّة فقط.
          m.remove('id');
          final r0 = Reminder.fromMap(m);
          if (existKeys.contains(key(r0))) continue;
          maxNid += 1;
          await remRepo.insert(r0.copyWith(notificationId: maxNid));
          existKeys.add(key(r0));
          addedReminders++;
        }
      }

      final extra =
          addedReminders > 0 ? ' و$addedReminders تنبيه' : '';
      return BackupResult(true, 'تم استيراد $added ملاحظة$extra');
    } catch (e) {
      return BackupResult(false, 'فشل الاستيراد: $e');
    }
  }

  /// إنشاء نسخة مشفّرة ومشاركتها مباشرة إلى أي تطبيق سحابي
  /// (Google Drive / سحابة هواوي / Telegram / البريد...) بضغطة واحدة.
  Future<BackupResult> shareBackupToCloud() async {
    try {
      final encrypted = await _buildTwoLayer(kind: 'share');
      if (!await _verifyBackupBytes(encrypted)) {
        return const BackupResult(false, 'فشل التحقّق من سلامة النسخة');
      }
      final stamp = DateFormat('yyyy-MM-dd_HHmm').format(DateTime.now());
      final fileName = 'Mulahazat_$stamp.$_ext';
      final tmpDir = await getTemporaryDirectory();
      final tmpPath = p.join(tmpDir.path, fileName);
      await File(tmpPath).writeAsBytes(encrypted, flush: true);

      await SharePlus.instance.share(ShareParams(
        files: [XFile(tmpPath, mimeType: 'application/octet-stream')],
        text: 'نسخة ملاحظات الاحتياطية (بلا كلمة مرور، والأسرار مشفّرة بمفتاح الجهاز)',
        subject: fileName,
      ));
      await _stamp(_kLastShare);
      return BackupResult(true, 'تمت مشاركة النسخة', filePath: tmpPath);
    } catch (e) {
      return BackupResult(false, 'فشل المشاركة: $e');
    }
  }

  /// إعدادات النسخة: تفضيلات SharedPreferences (عدا مفاتيح هذا الجهاز).
  /// بلا أي كلمة مرور أو مفاتيح داخل الملف.
  Future<Map<String, dynamic>> _settingsForBackup() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return <String, dynamic>{
        'prefs': {
          for (final k in prefs.getKeys())
            if (isPrefKeyBackedUp(k) &&
                encodePrefValue(prefs.get(k)) != null)
              k: encodePrefValue(prefs.get(k)),
        },
      };
    } catch (_) {
      return <String, dynamic>{'prefs': <String, dynamic>{}};
    }
  }

  /// يبني نسخة ذات طبقتين بلا كلمة مرور: العامة شاملة الملاحظات
  /// والإعدادات والمرفقات العامة مفتوحة، وكلمات المرور والخاصة
  /// ومرفقاتها ومفتاح الخزنة مشفّرة بمفتاح جهاز لا يُحفظ مع الملف.
  Future<Uint8List> _buildTwoLayer({String kind = 'manual'}) async {
    final db = await AppDatabase.instance.database;
    final tableRows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' "
        "AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'android_%'");
    final tables = <String, List<Map<String, Object?>>>{};
    for (final t in tableRows) {
      final name = t['name'] as String;
      tables[name] = await db.query(name);
    }
    final attachments = <String, List<int>>{};
    final attDir = await FileService.instance.attachmentsDir();
    if (await attDir.exists()) {
      for (final entity in attDir.listSync()) {
        if (entity is File) {
          attachments[p.basename(entity.path)] =
              await entity.readAsBytes();
        }
      }
    }
    final manifest = await currentManifest(kind: kind);
    final zip = buildTwoLayerZip(
      tables: tables,
      attachments: attachments,
      settings: await _settingsForBackup(),
      manifest: manifest,
      vaultKeyBase64: await VaultService.instance.exportKeyBase64(),
      secretsKey: await _secretsKey(),
    );
    return wrapWithManifest(zip, manifest);
  }

  /// تحقق سلامة نسخة جديدة: الطبقة العامة مقروءة وفيها جدول الملاحظات،
  /// وطبقة الأسرار تُفك بمفتاح هذا الجهاز.
  Future<bool> _verifyBackupBytes(Uint8List bytes) async {
    try {
      final two = parseTwoLayerZip(stripManifestHeader(bytes));
      if (two == null || !two.tables.containsKey('notes')) return false;
      if (two.hasSecrets) {
        two.decryptSecrets(await _secretsKey());
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// استعادة نسخة ذات طبقتين: العامة بلا كلمة مرور ولا بصمة، والأسرار
  /// فقط إن أذنت البصمة ([secretsAuthorized]) ووُجد مفتاح الجهاز.
  /// دون إذن/مفتاح تُستعاد العامة وتبقى الأسرار مقفلة بمحتوى مفرّغ
  /// (الأعداد محفوظة، ونسخة «قبل الاستعادة» تحفظ الحالة السابقة).
  Future<BackupResult> _restoreTwoLayer(Uint8List bytes,
      {required bool secretsAuthorized}) async {
    final two = parseTwoLayerZip(stripManifestHeader(bytes));
    if (two == null) {
      return const BackupResult(false, 'ملف النسخة تالف أو صيغته غير معروفة');
    }
    // فك الأسرار أولًا قبل لمس أي بيانات، حتى لا نصف-نستعيد عند فشلها.
    ({
      List<Map<String, Object?>> notes,
      List<Map<String, Object?>> checklist,
      List<Map<String, Object?>> reminders,
      Map<String, List<int>> attachments,
      String? vaultKey,
    })? secrets;
    var secretsLocked = false;
    if (two.hasSecrets) {
      if (secretsAuthorized && await hasSecretsKey()) {
        try {
          secrets = two.decryptSecrets(await _secretsKey());
        } catch (_) {
          secretsLocked = true;
        }
      } else {
        secretsLocked = true;
      }
    }

    final tables = {
      for (final e in two.tables.entries)
        e.key: [for (final r in e.value) Map<String, Object?>.from(r)],
    };
    if (secrets != null) {
      void mergeFull(String table, List<Map<String, Object?>> full) {
        final rows = tables[table];
        if (rows == null) return;
        final byId = {for (final r in full) r['id']: r};
        for (var i = 0; i < rows.length; i++) {
          final f = byId[rows[i]['id']];
          if (f != null) rows[i] = Map<String, Object?>.from(f);
        }
      }

      mergeFull('notes', secrets.notes);
      mergeFull('checklist_items', secrets.checklist);
      mergeFull('reminders', secrets.reminders);
    }

    final db = await AppDatabase.instance.database;
    await db.rawQuery('PRAGMA foreign_keys=OFF');
    try {
      await db.transaction((txn) async {
        for (final e in tables.entries) {
          final cols = await txn.rawQuery('PRAGMA table_info("${e.key}")');
          if (cols.isEmpty) continue; // جدول غير موجود في هذه النسخة
          final allowed = {for (final c in cols) c['name'] as String};
          await txn.delete(e.key);
          final batch = txn.batch();
          for (final row in e.value) {
            batch.insert(e.key, {
              for (final c in row.entries)
                if (allowed.contains(c.key))
                  c.key: decodeBackupValue(c.value),
            });
          }
          await batch.commit(noResult: true);
        }
      });
    } finally {
      await db.rawQuery('PRAGMA foreign_keys=ON');
    }

    // المرفقات: العامة دائمًا، والسرية فقط بعد فك طبقة الأسرار.
    final attDir = await FileService.instance.attachmentsDir();
    if (await attDir.exists()) {
      for (final e in attDir.listSync()) {
        if (e is File) await e.delete();
      }
    } else {
      await attDir.create(recursive: true);
    }
    for (final e in two.publicAttachments.entries) {
      await File(p.join(attDir.path, p.basename(e.key)))
          .writeAsBytes(e.value, flush: true);
    }
    if (secrets != null) {
      for (final e in secrets.attachments.entries) {
        await File(p.join(attDir.path, p.basename(e.key)))
            .writeAsBytes(e.value, flush: true);
      }
      final vk = secrets.vaultKey;
      if (vk != null && vk.isNotEmpty) {
        await VaultService.instance.importKeyBase64(vk);
      }
    }
    try {
      await relinkAttachmentPaths(db, attDir.path);
    } catch (_) {/* لا نُفشل الاستعادة بسبب إعادة الربط */}

    if (two.settings != null) {
      await _applyRestoredSettings(two.settings!);
    }
    await _stamp(_kLastRestore);
    return BackupResult(
        true,
        secretsLocked
            ? 'تمت استعادة النسخة بلا كلمة مرور، وبقيت كلمات المرور والخاصة مقفلة (تحتاج بصمتك على جهازها الأصلي)'
            : 'تمت الاستعادة بنجاح بلا كلمة مرور (الإعدادات تكتمل عند إعادة فتح التطبيق)');
  }

  /// تطبيق إعدادات مستعادة (تفضيلات + كلمة مرور تلقائي قديمة إن وُجدت).
  Future<void> _applyRestoredSettings(
      Map<String, dynamic> restoredSettings) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawPrefs = restoredSettings['prefs'];
      if (rawPrefs is Map) {
        for (final e in rawPrefs.entries) {
          final key = e.key.toString();
          if (!isPrefKeyBackedUp(key)) continue;
          final (value, ok) = decodePrefValue(e.value);
          if (!ok) continue;
          if (value is bool) {
            await prefs.setBool(key, value);
          } else if (value is int) {
            await prefs.setInt(key, value);
          } else if (value is double) {
            await prefs.setDouble(key, value);
          } else if (value is String) {
            await prefs.setString(key, value);
          } else if (value is List<String>) {
            await prefs.setStringList(key, value);
          }
        }
      }
      final autoPwd = restoredSettings['autoBackupPassword'];
      if (autoPwd is String && autoPwd.isNotEmpty) {
        await setAutoBackupPassword(autoPwd);
      }
    } catch (_) {/* لا تُفشل الاستعادة بسبب الإعدادات */}
  }

  /// يتيح للمستخدم اختيار ملفّ نسخة والتأكّد من سلامته (فكّ تشفير اختباريّ) دون
  /// استعادته — للاطمئنان أنّ النسخة قابلة للاستعادة وقت الحاجة.
  Future<BackupResult> verifyBackupFile({String? legacyPassword}) async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        dialogTitle: 'اختر ملف النسخة للتحقّق',
        type: FileType.any,
      );
      final path = picked?.files.single.path;
      if (path == null) return const BackupResult(false, 'لم يتم اختيار ملف');
      final bytes = await File(path).readAsBytes();
      final info = await inspectBackup(bytes, legacyPassword: legacyPassword);
      if (info.needsLegacyPassword) {
        return const BackupResult(
            false, 'هذه نسخة قديمة تحتاج كلمة مرورها للتحقق');
      }
      return BackupResult(
          info.ok,
          info.ok
              ? 'النسخة سليمة وقابلة للاستعادة ✓'
              : 'النسخة تالفة أو كلمة المرور خاطئة');
    } catch (e) {
      return BackupResult(false, 'تعذّر التحقّق: $e');
    }
  }

  /// استعادة نسخة احتياطية من ملف يختاره المستخدم.
  Future<BackupResult> importBackup(
      {String? legacyPassword, bool secretsAuthorized = false}) async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        dialogTitle: 'اختر ملف النسخة الاحتياطية',
        type: FileType.any,
      );
      if (picked == null || picked.files.isEmpty) {
        return const BackupResult(false, 'لم يتم اختيار ملف');
      }

      final path = picked.files.single.path;
      if (path == null) {
        return const BackupResult(false, 'تعذّر قراءة الملف');
      }

      final encrypted = await File(path).readAsBytes();
      await _safetySnapshotBeforeRestore();
      if (parseTwoLayerZip(stripManifestHeader(encrypted)) != null) {
        return _restoreTwoLayer(encrypted,
            secretsAuthorized: secretsAuthorized);
      }
      if (legacyPassword == null || legacyPassword.isEmpty) {
        return const BackupResult(
            false, 'هذه نسخة قديمة تحتاج كلمة مرورها للاستعادة');
      }
      return _restoreFromBytes(encrypted, legacyPassword);
    } catch (e) {
      return BackupResult(false, 'فشل الاستيراد: $e');
    }
  }

  /// يستبدل بادئات مسارات المرفقات القديمة (`<قديم>/attachments/`) بمجلد المرفقات
  /// الحاليّ [attDir] في كل الأعمدة النصية لكل الجداول. يعيد عدد الخلايا المعدّلة.
  static Future<int> relinkAttachmentPaths(
      DatabaseExecutor db, String attDir) async {
    final newPrefix = attDir.endsWith('/') ? attDir : '$attDir/';
    final re = RegExp(r'(/[A-Za-z0-9._\-/]+?)/attachments/');
    final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' "
        "AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'android_%'");
    final textCols = <String, List<String>>{};
    for (final t in tables) {
      final name = t['name'] as String;
      final cols = await db.rawQuery('PRAGMA table_info("$name")');
      textCols[name] = [
        for (final c in cols)
          if (((c['type'] as String?) ?? '').toUpperCase().contains('TEXT'))
            c['name'] as String
      ];
    }
    // اجمع البادئات القديمة المختلفة عن الحالية.
    final oldPrefixes = <String>{};
    for (final e in textCols.entries) {
      for (final c in e.value) {
        final rows = await db.rawQuery(
            'SELECT "$c" AS v FROM "${e.key}" WHERE "$c" LIKE ?',
            ['%/attachments/%']);
        for (final r in rows) {
          for (final m in re.allMatches((r['v'] as String?) ?? '')) {
            final old = '${m.group(1)}/attachments/';
            if (old != newPrefix) oldPrefixes.add(old);
          }
        }
      }
    }
    var changed = 0;
    for (final old in oldPrefixes) {
      for (final e in textCols.entries) {
        for (final c in e.value) {
          changed += await db.rawUpdate(
              'UPDATE "${e.key}" SET "$c" = REPLACE("$c", ?, ?) '
              'WHERE "$c" LIKE ?',
              [old, newPrefix, '%$old%']);
        }
      }
    }
    return changed;
  }

  /// المنطق المشترك لاستعادة نسخة مشفّرة من بايتاتها (يستخدمه الاستيراد اليدوي
  /// والاستعادة من النسخ التلقائية).
  Future<BackupResult> _restoreFromBytes(
      Uint8List encrypted, String password) async {
    late Uint8List zipped;
    try {
      zipped = await EncryptionService.instance
          .decryptBytesAsync(stripManifestHeader(encrypted), password);
    } catch (_) {
      return const BackupResult(false, 'كلمة المرور خاطئة أو الملف تالف');
    }

    final archive = ZipDecoder().decodeBytes(zipped);

    // استبدال قاعدة البيانات.
    final dbPath = await AppDatabase.instance.path;
    final attDir = await FileService.instance.attachmentsDir();

    // تنظيف المرفقات القديمة.
    if (await attDir.exists()) {
      for (final e in attDir.listSync()) {
        if (e is File) await e.delete();
      }
    }

    String? restoredKey;
    String? restoredVaultKey;
    Map<String, dynamic>? restoredSettings;
    for (final file in archive) {
      if (!file.isFile) continue;
      final data = file.content as List<int>;
      if (file.name == 'database.db') {
        await File(dbPath).writeAsBytes(data, flush: true);
      } else if (file.name == 'dbkey.txt') {
        restoredKey = utf8.decode(data);
      } else if (file.name == 'vaultkey.txt') {
        restoredVaultKey = utf8.decode(data);
      } else if (file.name == 'settings.json') {
        try {
          final decoded = jsonDecode(utf8.decode(data));
          if (decoded is Map<String, dynamic>) restoredSettings = decoded;
        } catch (_) {}
      } else if (file.name.startsWith('attachments/')) {
        final dest = p.join(attDir.path, p.basename(file.name));
        await File(dest).writeAsBytes(data, flush: true);
      }
    }

    // ضبط مفتاح التشفير ليطابق القاعدة المستعادة.
    if (restoredKey != null && restoredKey.isNotEmpty) {
      // نسخة مشفّرة: استخدم مفتاحها وتجاوز الترحيل.
      await DbKeyManager.instance.setKey(restoredKey);
      await DbKeyManager.instance.markMigrated();
    } else {
      // نسخة قديمة (غير مشفّرة): أعد الترحيل لتشفيرها بمفتاح هذا الجهاز.
      await DbKeyManager.instance.clearMigrated();
    }

    // مفتاح خزنة كلمات المرور يطابق القاعدة المستعادة (النسخ القديمة بلا
    // مفتاح: تبقى كلماتها المشفّرة محفوظة كما هي ولا تُمسح عند الحفظ).
    if (restoredVaultKey != null && restoredVaultKey.isNotEmpty) {
      await VaultService.instance.importKeyBase64(restoredVaultKey);
    }

    // إعادة فتح قاعدة البيانات بالبيانات المستعادة.
    await AppDatabase.instance.reopen();

    // المسارات المخزّنة مطلقة (تحوي مجلد التطبيق/اسم الحزمة). إن جاءت النسخة من
    // تثبيت آخر (حزمة أو مستخدم مختلف) نُعيد ربطها بمجلد المرفقات الحاليّ كي
    // تظهر الصور والصوت وملفات PDF بعد الاستعادة.
    try {
      await relinkAttachmentPaths(
          await AppDatabase.instance.database, attDir.path);
    } catch (_) {/* لا نُفشل الاستعادة بسبب إعادة الربط */}

    // استعادة الإعدادات (إن وُجدت؛ النسخ القديمة بلا settings.json).
    if (restoredSettings != null) {
      await _applyRestoredSettings(restoredSettings);
    }

    await _stamp(_kLastRestore);
    return const BackupResult(
        true, 'تمت الاستعادة بنجاح (الإعدادات تكتمل عند إعادة فتح التطبيق)');
  }
}
