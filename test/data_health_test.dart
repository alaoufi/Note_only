import 'package:flutter_test/flutter_test.dart';
import 'package:mudhakkarati/services/data_health.dart';

void main() {
  test('853 مقابل 825: الفرق غير الظاهرة والمطابقة تامة', () {
    const h = DataHealth(
      visible: 825,
      totalNonDeleted: 853,
      hiddenArchived: 10,
      hiddenPasswords: 8,
      hiddenTreatments: 5,
      hiddenLocked: 5,
      archived: 10,
      locked: 5,
      passwords: 8,
      treatments: 5,
      trash: 3,
      categories: 9,
      tags: 40,
      attachments: 120,
      reminders: 12,
      activeReminders: 4,
    );
    expect(h.hidden, 28);
    expect(h.reconciles, isTrue);
    expect(h.reconciliationLine, contains('853'));
    expect(h.reconciliationLine, contains('825'));
  });

  test('backupFreshness: مفقودة/قديمة/حديثة', () {
    final now = DateTime(2026, 12, 23);
    expect(backupFreshness(null, now), BackupFreshness.missing);
    expect(backupFreshness(DateTime(2026, 12, 10), now),
        BackupFreshness.stale);
    expect(backupFreshness(DateTime(2026, 12, 22), now),
        BackupFreshness.fresh);
  });
}
