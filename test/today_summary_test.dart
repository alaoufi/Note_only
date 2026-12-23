import 'package:flutter_test/flutter_test.dart';
import 'package:mudhakkarati/data/models/enums.dart';
import 'package:mudhakkarati/data/models/note.dart';
import 'package:mudhakkarati/data/models/reminder.dart';
import 'package:mudhakkarati/features/insights/today_summary_logic.dart';

Note _n(DateTime updated,
        {bool pinned = false, bool locked = false, NoteType type = NoteType.text}) =>
    Note(
      title: 'ن',
      isPinned: pinned,
      isLocked: locked,
      type: type,
      createdAt: updated,
      updatedAt: updated,
    );

Reminder _r(DateTime time, ReminderRepeat repeat, {bool active = true}) =>
    Reminder(
        time: time, repeat: repeat, isActive: active, notificationId: 1000);

void main() {
  final today = DateTime(2026, 12, 23, 12); // أربعاء
  group('تنبيهات اليوم', () {
    test('مرة واحدة اليوم فقط', () {
      expect(reminderOccursOn(_r(DateTime(2026, 12, 23, 9), ReminderRepeat.once), today), isTrue);
      expect(reminderOccursOn(_r(DateTime(2026, 12, 24, 9), ReminderRepeat.once), today), isFalse);
    });
    test('اليومي والأسبوعي بعد البداية', () {
      expect(reminderOccursOn(_r(DateTime(2026, 12, 1, 9), ReminderRepeat.daily), today), isTrue);
      // 2026-12-16 أربعاء أيضًا
      expect(reminderOccursOn(_r(DateTime(2026, 12, 16, 9), ReminderRepeat.weekly), today), isTrue);
      expect(reminderOccursOn(_r(DateTime(2026, 12, 17, 9), ReminderRepeat.weekly), today), isFalse);
      expect(reminderOccursOn(_r(DateTime(2027, 1, 1, 9), ReminderRepeat.daily), today), isFalse);
    });
    test('غير النشط لا يقع', () {
      expect(
          reminderOccursOn(
              _r(DateTime(2026, 12, 23, 9), ReminderRepeat.daily, active: false),
              today),
          isFalse);
    });
  });
  group('أقسام ملخص اليوم', () {
    test('المثبتة تستبعد المقفلة وكلمات المرور', () {
      final notes = [
        _n(today, pinned: true),
        _n(today, pinned: true, locked: true),
        _n(today, pinned: true, type: NoteType.password),
        _n(today),
      ];
      expect(pinnedNotes(notes).length, 1);
    });
    test('المعدّلة اليوم فقط ومرتبة الأحدث أولًا', () {
      final notes = [
        _n(DateTime(2026, 12, 23, 8)),
        _n(DateTime(2026, 12, 22, 23)),
        _n(DateTime(2026, 12, 23, 20)),
      ];
      final out = editedOnDay(notes, today);
      expect(out.length, 2);
      expect(out.first.updatedAt.hour, 20);
    });
  });
}
