/// أعداد كل وعاء بيانات، بتعريفات تطابق قوائم التطبيق نفسها، مع مطابقة
/// صريحة بين «الكل» الظاهرة وإجمالي غير المحذوفة (853 مقابل 825 سابقًا:
/// الفرق هو غير الظاهرة — مؤرشفة/مقفلة/كلمات مرور/علاجات).
class DataHealth {
  /// الظاهرة في «الكل» بالرئيسية (تعريف homeCounts/getNotes الافتراضي).
  final int visible;

  /// كل غير المحذوفة (عدد وسم النسخة الاحتياطية).
  final int totalNonDeleted;

  /// غير الظاهرة في «الكل» (تقسيم غير متداخل بأولوية: مؤرشفة، ثم كلمات
  /// مرور، ثم علاجات، ثم مقفلة) — مجموعها + visible = totalNonDeleted.
  final int hiddenArchived;
  final int hiddenPasswords;
  final int hiddenTreatments;
  final int hiddenLocked;

  /// أعداد قوائمها الخاصة كما تظهر فيها (قد تتداخل مع المؤرشفة).
  final int archived;
  final int locked;
  final int passwords;
  final int treatments;

  final int trash;
  final int categories;
  final int tags;
  final int attachments;
  final int reminders;
  final int activeReminders;

  const DataHealth({
    required this.visible,
    required this.totalNonDeleted,
    required this.hiddenArchived,
    required this.hiddenPasswords,
    required this.hiddenTreatments,
    required this.hiddenLocked,
    required this.archived,
    required this.locked,
    required this.passwords,
    required this.treatments,
    required this.trash,
    required this.categories,
    required this.tags,
    required this.attachments,
    required this.reminders,
    required this.activeReminders,
  });

  int get hidden =>
      hiddenArchived + hiddenPasswords + hiddenTreatments + hiddenLocked;

  /// المطابقة: الظاهرة + غير الظاهرة = الإجمالي.
  bool get reconciles => visible + hidden == totalNonDeleted;

  String get reconciliationLine =>
      'الكل الظاهرة $visible + غير الظاهرة $hidden '
      '(مؤرشفة $hiddenArchived · كلمات مرور $hiddenPasswords · '
      'علاجات $hiddenTreatments · مقفلة $hiddenLocked) '
      '= إجمالي غير المحذوفة $totalNonDeleted';
}

/// حالة النسخة الاحتياطية لتنبيه البطاقة: مفقودة/قديمة/حديثة.
enum BackupFreshness { missing, stale, fresh }

BackupFreshness backupFreshness(DateTime? latest, DateTime now,
    {int staleDays = 7}) {
  if (latest == null) return BackupFreshness.missing;
  return now.difference(latest) >= Duration(days: staleDays)
      ? BackupFreshness.stale
      : BackupFreshness.fresh;
}
