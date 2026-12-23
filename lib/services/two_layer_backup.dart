import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'backup_manifest.dart';
import 'encryption_service.dart';

/// نسخة احتياطية بطبقتين وبلا كلمة مرور نهائيًا:
///
/// - **الطبقة العامة**: كل الجداول (ملاحظات وإعدادات وتصنيفات ووسوم
///   وتنبيهات) والمرفقات العامة داخل ZIP مفتوح، تُستعاد بلا كلمة مرور
///   وبلا بصمة. صفوف كلمات المرور والملاحظات الخاصة موجودة فيها
///   **مفرّغة المحتوى** حتى تبقى الأعداد مطابقة دون كشف أي سر.
/// - **طبقة الأسرار**: المحتوى الكامل لكلمات المرور والملاحظات الخاصة
///   ومرفقاتها ومفتاح الخزنة، مشفّرة بمفتاح جهاز منفصل لا يُحفظ مع
///   الملف أبدًا، ولا تُفتح إلا بعد بصمة المستخدم/رمز جهازه. على جهاز
///   آخر بلا ذلك المفتاح تبقى الأسرار مقفلة وتُستعاد العامة وحدها.
const String kTwoLayerFormat = 'two-layer';
const String kSecretsEntry = 'secrets.enc';
const String kPublicEntry = 'public.json';
const String kFormatEntry = 'format.json';

/// هل صف الملاحظة سرّي (كلمة مرور أو خاصة مقفلة)؟
bool isSecretNoteRow(Map<String, Object?> row) =>
    row['type'] == 'password' || row['is_locked'] == 1;

/// أسماء ملفات المرفقات المرتبطة بملاحظات سرية (تذهب لطبقة الأسرار).
Set<String> secretAttachmentNames(
    List<Map<String, Object?>> noteRows) {
  final names = <String>{};
  void addPath(Object? v) {
    if (v is String && v.isNotEmpty) {
      names.add(v.split('/').last);
    }
  }

  for (final r in noteRows.where(isSecretNoteRow)) {
    addPath(r['image_path']);
    addPath(r['audio_path']);
    addPath(r['pdf_path']);
    addPath(r['drawing_path']);
    final atts = r['attachments'];
    if (atts is String && atts.isNotEmpty) {
      try {
        final decoded = jsonDecode(atts);
        if (decoded is List) {
          for (final a in decoded) {
            if (a is String) {
              addPath(a);
            } else if (a is Map) {
              addPath(a['path'] ?? a['name']);
            }
          }
        }
      } catch (_) {
        addPath(atts);
      }
    }
  }
  return names;
}

Object? _encodeValue(Object? v) {
  if (v is Uint8List) return {'__b64': base64Encode(v)};
  if (v is List<int>) return {'__b64': base64Encode(v)};
  return v;
}

/// يعيد قيمة عمود من JSON إلى نوعها الأصلي (BLOB يرجع بايتات).
Object? decodeBackupValue(Object? v) {
  if (v is Map && v['__b64'] is String) {
    return base64Decode(v['__b64'] as String);
  }
  return v;
}

Map<String, Object?> _encodeRow(Map<String, Object?> row) =>
    {for (final e in row.entries) e.key: _encodeValue(e.value)};

List<Map<String, Object?>> _decodeRows(Object? raw) {
  if (raw is! List) return const [];
  return [
    for (final r in raw)
      if (r is Map)
        {for (final e in r.entries) e.key.toString(): e.value},
  ];
}

/// يبني ملف النسخة ذات الطبقتين (ZIP مفتوح + طبقة أسرار مشفّرة).
/// [secretsKey] مفتاح جهاز من 32 بايت لا يُكتب في الملف أبدًا.
Uint8List buildTwoLayerZip({
  required Map<String, List<Map<String, Object?>>> tables,
  required Map<String, List<int>> attachments,
  required Map<String, dynamic> settings,
  required BackupManifest manifest,
  required String vaultKeyBase64,
  required Uint8List secretsKey,
}) {
  final notes = tables['notes'] ?? const <Map<String, Object?>>[];
  final secretIds = {
    for (final r in notes.where(isSecretNoteRow)) r['id'],
  };
  final secretAttNames = secretAttachmentNames(notes);

  // الطبقة العامة: نفس الصفوف مع تفريغ محتوى الأسرار فقط.
  final publicTables = <String, List<Map<String, Object?>>>{};
  for (final e in tables.entries) {
    publicTables[e.key] = [
      for (final row in e.value) _publicRow(e.key, row, secretIds),
    ];
  }

  // طبقة الأسرار: الصفوف الكاملة للأسرار وتوابعها ومرفقاتها ومفتاح الخزنة.
  final secrets = <String, dynamic>{
    'version': 2,
    'notes': [
      for (final r in notes.where(isSecretNoteRow)) _encodeRow(r),
    ],
    'checklist_items': [
      for (final r in tables['checklist_items'] ?? const [])
        if (secretIds.contains(r['note_id'])) _encodeRow(r),
    ],
    'reminders': [
      for (final r in tables['reminders'] ?? const [])
        if (secretIds.contains(r['note_id'])) _encodeRow(r),
    ],
    'attachments': {
      for (final e in attachments.entries)
        if (secretAttNames.contains(e.key)) e.key: base64Encode(e.value),
    },
    'vaultKey': vaultKeyBase64,
  };
  final secretsEnc = EncryptionService.instance.encryptBytesWithKey(
      Uint8List.fromList(utf8.encode(jsonEncode(secrets))), secretsKey);

  final archive = Archive();
  void add(String name, List<int> bytes) =>
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
  add(
      kFormatEntry,
      utf8.encode(jsonEncode(
          {'app': 'Mulahazat', 'format': kTwoLayerFormat, 'version': 2})));
  add(
      kPublicEntry,
      utf8.encode(jsonEncode({
        'tables': {
          for (final e in publicTables.entries)
            e.key: [for (final r in e.value) _encodeRow(r)],
        },
      })));
  add('settings.json', utf8.encode(jsonEncode(settings)));
  add('manifest.json', utf8.encode(jsonEncode(manifest.toJson())));
  for (final e in attachments.entries) {
    if (!secretAttNames.contains(e.key)) {
      add('attachments/${e.key}', e.value);
    }
  }
  add(kSecretsEntry, secretsEnc);
  final zipped = ZipEncoder().encode(archive);
  if (zipped == null) throw Exception('تعذّر إنشاء أرشيف النسخة');
  return Uint8List.fromList(zipped);
}

Map<String, Object?> _publicRow(
    String table, Map<String, Object?> row, Set<Object?> secretIds) {
  final out = Map<String, Object?>.from(row);
  switch (table) {
    case 'notes':
      if (secretIds.contains(row['id'])) {
        out['title'] = '';
        out['content'] = '';
        out['image_path'] = null;
        out['audio_path'] = null;
        out['pdf_path'] = null;
        out['drawing_path'] = null;
        out['attachments'] = null;
      }
    case 'checklist_items':
      if (secretIds.contains(row['note_id'])) out['text'] = '';
    case 'reminders':
      if (secretIds.contains(row['note_id'])) {
        out['title'] = '';
        out['location'] = '';
        out['attachment'] = '';
      }
  }
  return out;
}

/// نسخة ذات طبقتين مقروءة (الطبقة العامة فقط؛ الأسرار تبقى مشفّرة).
class TwoLayerBackup {
  final Map<String, List<Map<String, Object?>>> tables;
  final Map<String, dynamic>? settings;
  final BackupManifest? manifest;
  final Map<String, List<int>> publicAttachments;
  final Uint8List? secretsEncrypted;

  const TwoLayerBackup({
    required this.tables,
    required this.settings,
    required this.manifest,
    required this.publicAttachments,
    required this.secretsEncrypted,
  });

  bool get hasSecrets => secretsEncrypted != null;

  int get notesCount => tables['notes']?.length ?? 0;

  /// يفك طبقة الأسرار بمفتاح الجهاز (بعد البصمة). يرمي عند مفتاح خاطئ.
  ({
    List<Map<String, Object?>> notes,
    List<Map<String, Object?>> checklist,
    List<Map<String, Object?>> reminders,
    Map<String, List<int>> attachments,
    String? vaultKey,
  }) decryptSecrets(Uint8List secretsKey) {
    final enc = secretsEncrypted;
    if (enc == null) {
      return (
        notes: const [],
        checklist: const [],
        reminders: const [],
        attachments: const {},
        vaultKey: null,
      );
    }
    final plain =
        EncryptionService.instance.decryptBytesWithKey(enc, secretsKey);
    final decoded = jsonDecode(utf8.decode(plain));
    if (decoded is! Map) throw const FormatException('طبقة أسرار تالفة');
    final atts = <String, List<int>>{};
    final rawAtts = decoded['attachments'];
    if (rawAtts is Map) {
      for (final e in rawAtts.entries) {
        if (e.value is String) atts[e.key.toString()] = base64Decode(e.value);
      }
    }
    return (
      notes: _decodeRows(decoded['notes']),
      checklist: _decodeRows(decoded['checklist_items']),
      reminders: _decodeRows(decoded['reminders']),
      attachments: atts,
      vaultKey: decoded['vaultKey'] as String?,
    );
  }
}

/// يقرأ ملف نسخة ذات طبقتين، أو يعيد null إن لم يكن كذلك
/// (نسخة قديمة مشفّرة بكلمة مرور مثلًا).
TwoLayerBackup? parseTwoLayerZip(List<int> bytes) {
  try {
    final archive = ZipDecoder().decodeBytes(bytes);
    Map<String, dynamic>? format;
    Map<String, List<Map<String, Object?>>>? tables;
    Map<String, dynamic>? settings;
    BackupManifest? manifest;
    final atts = <String, List<int>>{};
    Uint8List? secrets;
    for (final f in archive) {
      if (!f.isFile) continue;
      final data = f.content as List<int>;
      switch (f.name) {
        case kFormatEntry:
          final d = jsonDecode(utf8.decode(data));
          if (d is Map<String, dynamic>) format = d;
        case kPublicEntry:
          final d = jsonDecode(utf8.decode(data));
          if (d is Map && d['tables'] is Map) {
            tables = {
              for (final e in (d['tables'] as Map).entries)
                e.key.toString(): _decodeRows(e.value),
            };
          }
        case 'settings.json':
          final d = jsonDecode(utf8.decode(data));
          if (d is Map<String, dynamic>) settings = d;
        case 'manifest.json':
          manifest = BackupManifest.fromJson(jsonDecode(utf8.decode(data)));
        case kSecretsEntry:
          secrets = Uint8List.fromList(data);
        default:
          if (f.name.startsWith('attachments/')) {
            atts[f.name.substring('attachments/'.length)] = data;
          }
      }
    }
    if (format?['format'] != kTwoLayerFormat || tables == null) return null;
    return TwoLayerBackup(
      tables: tables,
      settings: settings,
      manifest: manifest,
      publicAttachments: atts,
      secretsEncrypted: secrets,
    );
  } catch (_) {
    return null;
  }
}
