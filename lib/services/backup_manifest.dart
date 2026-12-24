import 'dart:convert';
import 'dart:typed_data';

/// وسم داخلي لملف النسخة الاحتياطية: تاريخ الأخذ والأعداد ونوع النسخة.
///
/// يُكتب الوسم في موضعين:
/// 1. ترويسة نصية في أول الملف (قبل البايتات المشفّرة) حتى يُقرأ عند فحص
///    النسخ وعرضها دون كلمة مرور، ويبقى معروفًا حتى لو تغيّر اسم الملف.
/// 2. ملف `manifest.json` داخل الأرشيف المشفّر نفسه.
///
/// النسخ القديمة بلا ترويسة تبقى قابلة للاستعادة كما هي؛ فقط لا وسم لها.
class BackupManifest {
  final DateTime createdAt;
  final int notes;
  final int categories;
  final int tags;
  final int attachments;

  /// نوع النسخة: manual / auto / pre-restore / share.
  final String kind;

  const BackupManifest({
    required this.createdAt,
    required this.notes,
    required this.categories,
    required this.tags,
    required this.attachments,
    required this.kind,
  });

  Map<String, dynamic> toJson() => {
        'app': 'Mulahazat',
        'type': 'backup-manifest',
        'version': 1,
        'createdAt': createdAt.toIso8601String(),
        'kind': kind,
        'counts': {
          'notes': notes,
          'categories': categories,
          'tags': tags,
          'attachments': attachments,
        },
      };

  static BackupManifest? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final created = DateTime.tryParse(raw['createdAt']?.toString() ?? '');
    if (created == null) return null;
    final counts = raw['counts'];
    int n(String k) =>
        counts is Map ? (counts[k] as num?)?.toInt() ?? 0 : 0;
    return BackupManifest(
      createdAt: created,
      notes: n('notes'),
      categories: n('categories'),
      tags: n('tags'),
      attachments: n('attachments'),
      kind: raw['kind']?.toString() ?? 'manual',
    );
  }

  String get kindLabel => switch (kind) {
        'auto' => 'تلقائية',
        'silent' => 'تلقائية صامتة (بعد تعديل)',
        'parallel' => 'موازية (تُحدَّث فوق نفسها بعد كل حفظ)',
        'pre-restore' => 'قبل الاستعادة',
        'share' => 'مشاركة سحابية',
        _ => 'يدوية',
      };
}

/// ترويسة الوسم: سطر واحد `MDKBK1:<base64(json)>\n` ثم البايتات المشفّرة.
const String kManifestHeaderMagic = 'MDKBK1:';

/// يغلّف البايتات المشفّرة بترويسة الوسم.
Uint8List wrapWithManifest(Uint8List encrypted, BackupManifest manifest) {
  final header =
      '$kManifestHeaderMagic${base64Encode(utf8.encode(jsonEncode(manifest.toJson())))}\n';
  final out = BytesBuilder()
    ..add(utf8.encode(header))
    ..add(encrypted);
  return out.toBytes();
}

/// يقرأ الوسم من ترويسة الملف إن وُجدت (دون فك تشفير).
BackupManifest? readManifestHeader(List<int> bytes) {
  try {
    final head = bytes.length > 8192 ? bytes.sublist(0, 8192) : bytes;
    final text = utf8.decode(head, allowMalformed: true);
    if (!text.startsWith(kManifestHeaderMagic)) return null;
    final nl = text.indexOf('\n');
    if (nl < 0) return null;
    final b64 = text.substring(kManifestHeaderMagic.length, nl).trim();
    return BackupManifest.fromJson(
        jsonDecode(utf8.decode(base64Decode(b64))));
  } catch (_) {
    return null;
  }
}

/// ينزع ترويسة الوسم إن وُجدت ويعيد البايتات المشفّرة وحدها.
/// النسخ القديمة بلا ترويسة تُعاد كما هي.
Uint8List stripManifestHeader(Uint8List bytes) {
  final magic = utf8.encode(kManifestHeaderMagic);
  if (bytes.length <= magic.length) return bytes;
  for (var i = 0; i < magic.length; i++) {
    if (bytes[i] != magic[i]) return bytes;
  }
  final nl = bytes.indexOf(0x0A);
  if (nl < 0 || nl > 8192) return bytes;
  return Uint8List.sublistView(bytes, nl + 1);
}
