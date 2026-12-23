/// ترميز إعدادات SharedPreferences داخل أرشيف النسخة المشفّر واستعادتها.
/// نقية (بلا منصّة) حتى تُختبر باختبارات وحدة.

/// مفاتيح لا تدخل النسخة: مسارات/طوابع خاصة بهذا الجهاز، أو علامات
/// تشغيل لمرة واحدة — استعادتها على جهاز آخر تضرّ ولا تنفع.
const Set<String> kExcludedPrefKeys = {
  'auto_backup_dir',
  'auto_backup_bootstrapped',
  'last_backup_local',
  'last_backup_share',
  'last_restore',
  'last_auto_backup',
  'ext_backup_reminder_snooze',
};

bool isPrefKeyBackedUp(String key) => !kExcludedPrefKeys.contains(key);

/// يرمّز قيمة تفضيل مع نوعها (bool/int/double/String/List<String>).
/// يعيد null لما لا يُدعم.
Map<String, dynamic>? encodePrefValue(Object? value) {
  if (value is bool) return {'t': 'bool', 'v': value};
  if (value is int) return {'t': 'int', 'v': value};
  if (value is double) return {'t': 'double', 'v': value};
  if (value is String) return {'t': 'string', 'v': value};
  if (value is List) {
    return {'t': 'stringList', 'v': value.map((e) => e.toString()).toList()};
  }
  return null;
}

/// يفكّ ترميز قيمة؛ يعيد (قيمة، صالحة). int في JSON قد يعود double.
(Object?, bool) decodePrefValue(Object? raw) {
  if (raw is! Map) return (null, false);
  final v = raw['v'];
  switch (raw['t']) {
    case 'bool':
      return v is bool ? (v, true) : (null, false);
    case 'int':
      return v is num ? (v.toInt(), true) : (null, false);
    case 'double':
      return v is num ? (v.toDouble(), true) : (null, false);
    case 'string':
      return v is String ? (v, true) : (null, false);
    case 'stringList':
      return v is List
          ? (v.map((e) => e.toString()).toList(), true)
          : (null, false);
    default:
      return (null, false);
  }
}

/// ينظّف اسم ملف نسخة يختاره المستخدم: بلا مسارات/رموز ممنوعة،
/// ويضمن امتداد .mdkbak مرة واحدة.
String sanitizeBackupFileName(String input, String fallback) {
  var name = input.trim().replaceAll(RegExp(r'[/\\:*?"<>|]'), '_');
  if (name.toLowerCase().endsWith('.mdkbak')) {
    name = name.substring(0, name.length - '.mdkbak'.length).trim();
  }
  if (name.isEmpty) name = fallback;
  if (name.length > 80) name = name.substring(0, 80).trim();
  return '$name.mdkbak';
}

/// حدّ النسخ الصامتة المحفوظة (الأقدم يُحذف).
const int kSilentBackupKeep = 10;
