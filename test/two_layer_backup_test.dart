import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mudhakkarati/services/backup_manifest.dart';
import 'package:mudhakkarati/services/two_layer_backup.dart';

void main() {
  final key = Uint8List.fromList(List.generate(32, (i) => i + 1));
  final manifest = BackupManifest(
    createdAt: DateTime(2026, 12, 24),
    notes: 3,
    categories: 1,
    tags: 1,
    attachments: 1,
    kind: 'manual',
  );

  Uint8List build() => buildTwoLayerZip(
        tables: {
          'notes': [
            {
              'id': 1,
              'title': 'عامة',
              'content': 'نص عام',
              'type': 'text',
              'is_locked': 0,
            },
            {
              'id': 2,
              'title': 'حساب بنكي',
              'content': 'كلمة-سر-حقيقية',
              'type': 'password',
              'is_locked': 0,
              'attachments': '["secret.png"]',
            },
            {
              'id': 3,
              'title': 'خاصة',
              'content': 'محتوى خاص',
              'type': 'text',
              'is_locked': 1,
            },
          ],
          'categories': [
            {'id': 1, 'name': 'شخصي'}
          ],
          'tags': [
            {'id': 1, 'name': 'وسم'}
          ],
          'checklist_items': [
            {'id': 1, 'note_id': 3, 'text': 'عنصر خاص', 'is_done': 0}
          ],
          'reminders': [
            {'id': 1, 'note_id': 2, 'title': 'تنبيه سري', 'time': 1}
          ],
        },
        attachments: {
          'public.png': [1, 2, 3],
          'secret.png': [4, 5, 6],
        },
        settings: const {
          'prefs': {'theme': 'dark'}
        },
        manifest: manifest,
        vaultKeyBase64: base64Encode(List.filled(32, 7)),
        secretsKey: key,
      );

  test('العامة بلا كلمة مرور والأعداد محفوظة والأسرار مفرّغة', () {
    final parsed = parseTwoLayerZip(build());
    expect(parsed, isNotNull);
    expect(parsed!.notesCount, 3);
    final notes = parsed.tables['notes']!;
    expect(notes[0]['title'], 'عامة');
    expect(notes[1]['title'], '');
    expect(notes[1]['content'], '');
    expect(notes[2]['content'], '');
    expect(parsed.settings, isNotNull);
    expect(parsed.publicAttachments.keys, ['public.png']);
    expect(parsed.hasSecrets, isTrue);
  });

  test('السر والمفتاح لا يظهران في بايتات الملف', () {
    final text = utf8.decode(build(), allowMalformed: true);
    expect(text.contains('كلمة-سر-حقيقية'), isFalse);
    expect(text.contains('محتوى خاص'), isFalse);
    expect(text.contains(base64Encode(key)), isFalse);
  });

  test('الأسرار تُفتح بمفتاح الجهاز فقط', () {
    final parsed = parseTwoLayerZip(build())!;
    expect(
      () => parsed.decryptSecrets(Uint8List.fromList(List.filled(32, 0))),
      throwsA(isA<FormatException>()),
    );
    final secrets = parsed.decryptSecrets(key);
    expect(secrets.notes.length, 2);
    expect(
        secrets.notes.map((r) => r['content']), contains('كلمة-سر-حقيقية'));
    expect(secrets.checklist.single['text'], 'عنصر خاص');
    expect(secrets.reminders.single['title'], 'تنبيه سري');
    expect(secrets.attachments.keys, ['secret.png']);
    expect(secrets.vaultKey, base64Encode(List.filled(32, 7)));
  });

  test('ملف ليس ذات طبقتين يعيد null (نسخة قديمة)', () {
    expect(parseTwoLayerZip(utf8.encode('MDK3-old-encrypted')), isNull);
  });
}
