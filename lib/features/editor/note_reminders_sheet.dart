import 'package:flutter/material.dart';

import '../../data/database/app_database.dart';
import '../../data/models/enums.dart';
import '../../data/models/reminder.dart';
import '../../data/repositories/reminder_repository.dart';
import '../../services/notification_service.dart';

/// تسميات عربية لتكرار التذكير (نقية — قابلة للاختبار).
String reminderRepeatLabel(ReminderRepeat r) => switch (r) {
      ReminderRepeat.once => 'مرة واحدة',
      ReminderRepeat.daily => 'يوميًا',
      ReminderRepeat.weekly => 'أسبوعيًا',
      ReminderRepeat.monthly => 'شهريًا',
      ReminderRepeat.yearly => 'سنويًا',
      ReminderRepeat.hijriYearly => 'سنويًا (هجري)',
    };

/// تسميات عربية لأهمية التذكير (نقية — قابلة للاختبار).
String reminderImportanceLabel(ReminderImportance i) => switch (i) {
      ReminderImportance.low => 'هادئ (بلا صوت)',
      ReminderImportance.medium => 'متوسط (صوت)',
      ReminderImportance.high => 'عالٍ (صوت واهتزاز)',
      ReminderImportance.critical => 'منبّه (شاشة كاملة وإصرار)',
    };

String _fmt(DateTime d) =>
    '${d.year}/${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')} '
    '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

/// إدارة التنبيهات الاحترافية المتعددة لملاحظة واحدة: قائمة، إضافة
/// (وقت + تكرار + أهمية)، حذف — كلها مجدولة فعليًا عبر NotificationService
/// ومحفوظة في جدول reminders. مستقلة تمامًا عن التذكير البسيط (reminderAt).
Future<void> showNoteRemindersSheet(
  BuildContext context, {
  required int noteId,
  required String noteTitle,
  required String noteBody,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _NoteRemindersSheet(
        noteId: noteId, noteTitle: noteTitle, noteBody: noteBody),
  );
}

class _NoteRemindersSheet extends StatefulWidget {
  final int noteId;
  final String noteTitle;
  final String noteBody;
  const _NoteRemindersSheet(
      {required this.noteId, required this.noteTitle, required this.noteBody});

  @override
  State<_NoteRemindersSheet> createState() => _NoteRemindersSheetState();
}

class _NoteRemindersSheetState extends State<_NoteRemindersSheet> {
  final _repo = ReminderRepository(AppDatabase.instance);
  List<Reminder> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final items = await _repo.getAllForNote(widget.noteId);
    if (!mounted) return;
    setState(() {
      _items = items;
      _loading = false;
    });
  }

  Future<T?> _pick<T>(String title, List<(T, String)> options) {
    return showModalBottomSheet<T>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
              leading: IconButton(
                tooltip: 'رجوع',
                icon: const Icon(Icons.arrow_back),
                onPressed: () => Navigator.pop(ctx),
              ),
              title:
                  Text(title, style: const TextStyle(fontWeight: FontWeight.bold))),
          for (final (value, label) in options)
            ListTile(title: Text(label), onTap: () => Navigator.pop(ctx, value)),
        ]),
      ),
    );
  }

  Future<void> _add() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: now,
      lastDate: now.add(const Duration(days: 366 * 5)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(now.add(const Duration(hours: 1))),
    );
    if (time == null || !mounted) return;
    final when =
        DateTime(date.year, date.month, date.day, time.hour, time.minute);
    final repeat = await _pick<ReminderRepeat>('تكرار التنبيه', [
      for (final r in ReminderRepeat.values) (r, reminderRepeatLabel(r)),
    ]);
    if (repeat == null || !mounted) return;
    if (repeat == ReminderRepeat.once && !when.isAfter(DateTime.now())) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('اختر وقتًا في المستقبل')));
      return;
    }
    final importance =
        await _pick<ReminderImportance>('أهمية التنبيه', [
      for (final i in ReminderImportance.values)
        (i, reminderImportanceLabel(i)),
    ]);
    if (importance == null || !mounted) return;
    final reminder = Reminder(
      noteId: widget.noteId,
      time: when,
      repeat: repeat,
      importance: importance,
      notificationId: await _repo.nextNotificationId(),
    );
    final id = await _repo.insert(reminder);
    await NotificationService.instance.schedule(
        reminder.copyWith(id: id), widget.noteTitle, widget.noteBody);
    await _reload();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              'أُضيف تنبيه ${_fmt(when)} (${reminderRepeatLabel(repeat)})')));
    }
  }

  Future<void> _delete(Reminder r) async {
    await NotificationService.instance.cancel(r.notificationId);
    if (r.id != null) await _repo.delete(r.id!);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: IconButton(
              tooltip: 'رجوع',
              icon: const Icon(Icons.arrow_back),
              onPressed: () => Navigator.pop(context),
            ),
            title: const Text('تنبيهات الملاحظة',
                style: TextStyle(fontWeight: FontWeight.bold)),
            subtitle: const Text('تنبيهات متعددة بتكرار وأهمية — بجانب التذكير البسيط'),
          ),
          if (_loading)
            const Padding(
                padding: EdgeInsets.all(16),
                child: CircularProgressIndicator())
          else if (_items.isEmpty)
            const Padding(
                padding: EdgeInsets.all(16),
                child: Text('لا تنبيهات بعد لهذه الملاحظة'))
          else
            ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.45),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _items.length,
                itemBuilder: (_, i) {
                  final r = _items[i];
                  return ListTile(
                    leading: Icon(
                        r.importance == ReminderImportance.critical
                            ? Icons.alarm
                            : Icons.notifications_outlined),
                    title: Text(_fmt(r.time)),
                    subtitle: Text(
                        '${reminderRepeatLabel(r.repeat)} • ${reminderImportanceLabel(r.importance)}'),
                    trailing: IconButton(
                      tooltip: 'حذف التنبيه',
                      icon: const Icon(Icons.delete_outline, color: Colors.red),
                      onPressed: () => _delete(r),
                    ),
                  );
                },
              ),
            ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.add_alarm_outlined),
            title: const Text('إضافة تنبيه'),
            onTap: _add,
          ),
        ]),
      ),
    );
  }
}
