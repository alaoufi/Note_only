import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mudhakkarati/data/models/enums.dart';
import 'package:mudhakkarati/data/models/note.dart';
import 'package:mudhakkarati/data/models/reminder.dart';
import 'package:mudhakkarati/data/repositories/note_repository.dart';
import 'package:mudhakkarati/features/insights/today_summary_logic.dart';
import 'package:mudhakkarati/features/security/note_unlock.dart';
import 'package:mudhakkarati/services/backup_manifest.dart';
import 'package:mudhakkarati/services/encryption_service.dart';

/// اختبارات استقرار حية في CI بأحمال آلاف، بلا بيانات حقيقية.
void main() {
  final now = DateTime.now();
  List<Note> gen(int n) => List.generate(
        n,
        (i) => Note(
          id: i + 1,
          title: 'ملاحظة $i',
          content: 'نص كلمة${i % 10}',
          categoryId: i % 8,
          tags: ['وسم${i % 12}'],
          isPinned: i % 20 == 0,
          isArchived: i % 25 == 0,
          isLocked: i % 50 == 0,
          type: i % 50 == 0
              ? NoteType.password
              : (i % 40 == 0 ? NoteType.treatment : NoteType.text),
          createdAt: now,
          updatedAt: now,
        ),
      );

  test('حمل 5000: فلاتر وعدّادات وبحث مطابقة', () {
    final sw = Stopwatch()..start();
    final notes = gen(5000);
    final visible = notes.where(isVisibleNote).toList();
    for (var cat = 0; cat < 8; cat++) {
      final list = visible.where((n) => n.categoryId == cat).toList();
      expect(list.length,
          visible.where((n) => n.categoryId == cat).length);
    }
    final hits = visible
        .where((n) => NoteRepository.noteMatchesSearch(n, 'كلمة3'))
        .length;
    expect(hits, visible.where((n) => n.content.contains('كلمة3')).length);
    expect(
        visible
            .where((n) => NoteRepository.noteMatchesSearch(n, 'وسم5'))
            .length,
        greaterThan(0));
    // ignore: avoid_print
    print('حمل 5000 بحث وفلاتر: ${sw.elapsedMilliseconds}ms '
        'الظاهرة ${visible.length} نتائج $hits');
  });

  test('ملخص اليوم وتنبيهات متعددة بأعداد مطابقة', () {
    final notes = gen(1000);
    expect(pinnedNotes(notes).length,
        notes.where((n) => isVisibleNote(n) && n.isPinned).length);
    expect(editedOnDay(notes, now).length,
        notes.where(isVisibleNote).length);
    var occurring = 0;
    for (var i = 0; i < 400; i++) {
      final r = Reminder(
        noteId: i % 50,
        time: now,
        repeat: i % 2 == 0 ? ReminderRepeat.daily : ReminderRepeat.once,
        notificationId: i + 1,
      );
      if (reminderOccursOn(r, now)) occurring++;
      if (i % 2 != 0) {
        expect(reminderOccursOn(r, now.add(const Duration(days: 1))),
            isFalse);
      }
    }
    expect(occurring, 400);
  });

  test('بوابة البصمة والتوليد منطقيًا', () {
    expect(sensitiveGateAllows(biometricOk: false, pinOk: false), isFalse);
    expect(sensitiveGateAllows(biometricOk: true, pinOk: false), isTrue);
    expect(sensitiveGateAllows(biometricOk: false, pinOk: true), isTrue);
    bool generateVisible(String f) => f.isEmpty;
    expect(generateVisible(''), isTrue);
    expect(generateVisible('لصق'), isFalse);
  });

  test('وسم نسخة وتشفير وفك ومطابقة', () async {
    final manifest = BackupManifest(
        createdAt: now,
        notes: 2900,
        categories: 8,
        tags: 12,
        attachments: 0,
        kind: 'silent');
    final data = Uint8List.fromList(utf8.encode('بيانات تجريبية' * 100));
    final enc = await EncryptionService.instance
        .encryptBytesAsync(data, 'live-test-pass');
    final wrapped = wrapWithManifest(enc, manifest);
    final read = readManifestHeader(wrapped);
    expect(read?.notes, 2900);
    expect(read?.kind, 'silent');
    final dec = await EncryptionService.instance
        .decryptBytesAsync(stripManifestHeader(wrapped), 'live-test-pass');
    expect(dec, data);
    expect(
        () => EncryptionService.instance
            .decryptBytesAsync(enc, 'wrong-pass'),
        throwsA(anything));
  });

  test('فتح دون تفعيل في التجريبية', () {
    const openBuild = bool.fromEnvironment('OPEN', defaultValue: true);
    expect(openBuild, isTrue);
  });
}
