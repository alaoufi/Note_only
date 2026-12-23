import 'package:flutter_test/flutter_test.dart';
import 'package:mudhakkarati/services/backup_settings.dart';

void main() {
  test('ترميز/فك كل أنواع التفضيلات', () {
    for (final v in [true, 42, 1.5, 'نص', ['a', 'b']]) {
      final (back, ok) = decodePrefValue(encodePrefValue(v));
      expect(ok, isTrue);
      expect(back, v);
    }
    expect(decodePrefValue({'t': 'int', 'v': 3.0}).$1, 3);
    expect(decodePrefValue({'t': 'x', 'v': 1}).$2, isFalse);
    expect(encodePrefValue(null), isNull);
  });

  test('مفاتيح الجهاز الخاصة مستبعدة', () {
    expect(isPrefKeyBackedUp('theme_mode'), isTrue);
    expect(isPrefKeyBackedUp('auto_backup_dir'), isFalse);
    expect(isPrefKeyBackedUp('last_restore'), isFalse);
  });

  test('تنظيف اسم ملف النسخة', () {
    expect(sanitizeBackupFileName('نسختي', 'x'), 'نسختي.mdkbak');
    expect(sanitizeBackupFileName('a/b:c.mdkbak', 'x'), 'a_b_c.mdkbak');
    expect(sanitizeBackupFileName('  ', 'Mulahazat_1'), 'Mulahazat_1.mdkbak');
  });
}
