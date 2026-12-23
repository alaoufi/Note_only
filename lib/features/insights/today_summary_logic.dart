import '../../data/models/enums.dart';
import '../../data/models/note.dart';
import '../../data/models/reminder.dart';

/// منطق ملخص اليوم (نقي — قابل للاختبار). كل قسم يُبنى قائمةً واحدة،
/// وعدده المعروض هو طول قائمته نفسها فيطابقها دائمًا.

/// الظاهرة في «الكل»: نفس تعريف القائمة الرئيسية والعدّادات.
bool isVisibleNote(Note n) =>
    !n.isDeleted &&
    !n.isArchived &&
    !n.isLocked &&
    n.type != NoteType.password &&
    n.type != NoteType.treatment;

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// هل يقع التنبيه في [day]؟ يشمل المتكرر (يومي/أسبوعي/شهري/سنوي) بعد
/// تاريخ بدايته. الهجري السنوي يُحسب بيومه الميلادي الأصلي فقط هنا.
bool reminderOccursOn(Reminder r, DateTime day, {bool ignoreActive = false}) {
  if (!r.isActive && !ignoreActive) return false;
  final start = DateTime(r.time.year, r.time.month, r.time.day);
  final d = DateTime(day.year, day.month, day.day);
  if (d.isBefore(start)) return false;
  return switch (r.repeat) {
    ReminderRepeat.once => _sameDay(r.time, day),
    ReminderRepeat.daily => true,
    ReminderRepeat.weekly => r.time.weekday == day.weekday,
    ReminderRepeat.monthly => r.time.day == day.day,
    ReminderRepeat.yearly ||
    ReminderRepeat.hijriYearly =>
      r.time.month == day.month && r.time.day == day.day,
  };
}

/// المثبتة الظاهرة، الأحدث تعديلًا أولًا.
List<Note> pinnedNotes(List<Note> notes) {
  final out = notes.where((n) => isVisibleNote(n) && n.isPinned).toList()
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  return out;
}

/// المعدّلة في [day] الظاهرة، الأحدث أولًا.
List<Note> editedOnDay(List<Note> notes, DateTime day) {
  final out = notes
      .where((n) => isVisibleNote(n) && _sameDay(n.updatedAt, day))
      .toList()
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  return out;
}
