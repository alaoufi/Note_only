import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/database/app_database.dart';
import '../../data/models/enums.dart';
import '../../data/models/note.dart';
import '../../data/models/reminder.dart';
import '../../data/repositories/reminder_repository.dart';
import '../../services/notification_service.dart';
import '../../services/security_service.dart';
import '../../widgets/ui_kit.dart';
import '../editor/note_editor_screen.dart';
import '../editor/note_reminders_sheet.dart';
import '../editor/rich_text_field.dart';
import '../home/notes_provider.dart';
import '../security/note_unlock.dart';
import 'today_summary_logic.dart';

typedef _Entry = ({
  String title,
  DateTime time,
  Note? note,
  Reminder? reminder,
  bool active,
});

/// ملخص اليوم في شاشة واحدة: تنبيهات اليوم، المعدّلة اليوم، المثبتة.
/// عدد كل قسم هو طول قائمته المعروضة نفسها. تنبيهات اليوم تُدار من هنا
/// مباشرة (تعديل/تنشيط/إيقاف/حذف) دون فتح الملاحظة، والموقوفة تظهر
/// باهتة حتى يمكن إعادة تنشيطها من نفس الشاشة.
class TodaySummaryScreen extends StatefulWidget {
  const TodaySummaryScreen({super.key});

  @override
  State<TodaySummaryScreen> createState() => _TodaySummaryScreenState();
}

class _TodaySummaryScreenState extends State<TodaySummaryScreen> {
  /// التذكير البسيط (reminderAt) لا علم نشاط له في القاعدة؛ إيقافه من هنا
  /// يُحفظ في الإعدادات حتى يبقى ظاهرًا موقوفًا وقابلًا لإعادة التنشيط.
  static const _simpleOffKey = 'today_simple_reminder_off_ids';

  bool _loading = true;
  List<_Entry> _reminders = [];
  List<Note> _edited = [];
  List<Note> _pinned = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<Set<int>> _simpleOffIds() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_simpleOffKey) ?? [])
        .map(int.tryParse)
        .whereType<int>()
        .toSet();
  }

  Future<void> _setSimpleOff(int noteId, bool off) async {
    final prefs = await SharedPreferences.getInstance();
    final ids = await _simpleOffIds();
    off ? ids.add(noteId) : ids.remove(noteId);
    await prefs.setStringList(
        _simpleOffKey, ids.map((e) => '$e').toList());
  }

  Future<void> _load() async {
    final provider = context.read<NotesProvider>();
    final today = DateTime.now();
    final all = await provider.notes.getNotes();
    final visibleById = {for (final n in all) if (n.id != null) n.id!: n};
    // كل التنبيهات لا النشطة فقط: الموقوف اليوم يظهر باهتًا لإعادة تنشيطه.
    final reminders = await ReminderRepository(AppDatabase.instance).getAll();
    final simpleOff = await _simpleOffIds();
    final entries = <_Entry>[];
    for (final r in reminders) {
      if (!reminderOccursOn(r, today, ignoreActive: true)) continue;
      if (r.noteId == null) {
        entries.add((
          title: (r.title == null || r.title!.trim().isEmpty)
              ? 'تنبيه'
              : r.title!,
          time: r.time,
          note: null,
          reminder: r,
          active: r.isActive,
        ));
      } else {
        // لا نعرض تنبيه ملاحظة غير ظاهرة (مقفلة/كلمات مرور/مؤرشفة) حفاظًا
        // على الخصوصية وبنفس تعريف القائمة الرئيسية.
        final note = visibleById[r.noteId];
        if (note == null) continue;
        entries.add((
          title: note.title.trim().isEmpty ? 'ملاحظة بلا عنوان' : note.title,
          time: r.time,
          note: note,
          reminder: r,
          active: r.isActive,
        ));
      }
    }
    // التذكير البسيط داخل الملاحظة (reminderAt) إن كان اليوم.
    for (final n in all) {
      final at = n.reminderAt;
      if (at != null &&
          at.year == today.year &&
          at.month == today.month &&
          at.day == today.day) {
        entries.add((
          title: n.title.trim().isEmpty ? 'ملاحظة بلا عنوان' : n.title,
          time: at,
          note: n,
          reminder: null,
          active: n.id == null || !simpleOff.contains(n.id),
        ));
      }
    }
    entries.sort((a, b) => a.time.compareTo(b.time));
    if (!mounted) return;
    setState(() {
      _reminders = entries;
      _edited = editedOnDay(all, today);
      _pinned = pinnedNotes(all);
      _loading = false;
    });
  }

  Future<void> _open(Note note) async {
    final catLocked = note.categoryId != null &&
        await SecurityService.instance.isCategoryLocked(note.categoryId!);
    if (catLocked) {
      if (!mounted) return;
      if (!await ensureUnlocked(context)) return;
    }
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => NoteEditorScreen(noteId: note.id)),
    );
    if (mounted) _load();
  }

  void _snack(String msg) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  String _bodyOf(Note? note, String fallback) {
    if (note == null) return fallback;
    return note.type == NoteType.text
        ? richToPlainText(note.content)
        : note.title;
  }

  Future<bool> _confirmDelete(_Entry e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف التنبيه؟'),
        content: Text('سيُحذف تنبيه «${e.title}» الساعة ${_time(e.time)} '
            'نهائيًا وتُلغى جدولته.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _delete(_Entry e) async {
    if (!await _confirmDelete(e) || !mounted) return;
    final r = e.reminder;
    if (r != null) {
      await NotificationService.instance.cancel(r.notificationId);
      if (r.id != null) {
        await ReminderRepository(AppDatabase.instance).delete(r.id!);
      }
    } else if (e.note?.id != null) {
      final provider = context.read<NotesProvider>();
      await provider.notes.updateNote(e.note!.copyWith(clearReminder: true));
      await NotificationService.instance.cancelNoteReminder(e.note!.id!);
      await _setSimpleOff(e.note!.id!, false);
      await provider.refresh();
    }
    _snack('حُذف التنبيه');
    await _load();
  }

  Future<void> _toggle(_Entry e) async {
    final r = e.reminder;
    if (r != null) {
      final updated = r.copyWith(isActive: !r.isActive);
      await ReminderRepository(AppDatabase.instance).update(updated);
      if (updated.isActive) {
        await NotificationService.instance
            .schedule(updated, e.title, _bodyOf(e.note, e.title));
      } else {
        await NotificationService.instance.cancel(r.notificationId);
      }
      _snack(updated.isActive ? 'نُشّط التنبيه' : 'أُوقف التنبيه');
    } else if (e.note?.id != null) {
      final note = e.note!;
      if (e.active) {
        await NotificationService.instance.cancelNoteReminder(note.id!);
        await _setSimpleOff(note.id!, true);
        _snack('أُوقف التنبيه');
      } else {
        await _setSimpleOff(note.id!, false);
        await NotificationService.instance.scheduleNoteReminder(
            note.id!, e.time, note.title, _bodyOf(note, note.title),
            repeatSound: note.reminderRepeatSound);
        _snack(e.time.isAfter(DateTime.now())
            ? 'نُشّط التنبيه'
            : 'نُشّط التنبيه، لكن وقته اليوم فات');
      }
    }
    await _load();
  }

  Future<T?> _pick<T>(String title, List<(T, String)> options) {
    return showModalBottomSheet<T>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
              title: Text(title,
                  style: const TextStyle(fontWeight: FontWeight.bold))),
          for (final (value, label) in options)
            ListTile(title: Text(label), onTap: () => Navigator.pop(ctx, value)),
        ]),
      ),
    );
  }

  Future<DateTime?> _pickWhen(DateTime initial) async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year - 1),
      lastDate: now.add(const Duration(days: 366 * 5)),
    );
    if (date == null || !mounted) return null;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null || !mounted) return null;
    return DateTime(date.year, date.month, date.day, time.hour, time.minute);
  }

  Future<void> _edit(_Entry e) async {
    final when = await _pickWhen(e.time);
    if (when == null || !mounted) return;
    final r = e.reminder;
    if (r != null) {
      final repeat = await _pick<ReminderRepeat>('تكرار التنبيه', [
        for (final v in ReminderRepeat.values) (v, reminderRepeatLabel(v)),
      ]);
      if (repeat == null || !mounted) return;
      if (repeat == ReminderRepeat.once && !when.isAfter(DateTime.now())) {
        _snack('اختر وقتًا في المستقبل');
        return;
      }
      final importance = await _pick<ReminderImportance>('أهمية التنبيه', [
        for (final v in ReminderImportance.values)
          (v, reminderImportanceLabel(v)),
      ]);
      if (importance == null || !mounted) return;
      final updated =
          r.copyWith(time: when, repeat: repeat, importance: importance);
      await ReminderRepository(AppDatabase.instance).update(updated);
      await NotificationService.instance.cancel(r.notificationId);
      if (updated.isActive) {
        await NotificationService.instance
            .schedule(updated, e.title, _bodyOf(e.note, e.title));
      }
      _snack('عُدّل التنبيه');
    } else if (e.note?.id != null) {
      if (!when.isAfter(DateTime.now())) {
        _snack('اختر وقتًا في المستقبل');
        return;
      }
      final provider = context.read<NotesProvider>();
      final note = e.note!.copyWith(reminderAt: when);
      await provider.notes.updateNote(note);
      await _setSimpleOff(note.id!, false);
      await NotificationService.instance.scheduleNoteReminder(
          note.id!, when, note.title, _bodyOf(note, note.title),
          repeatSound: note.reminderRepeatSound);
      await provider.refresh();
      _snack('عُدّل التنبيه');
    }
    await _load();
  }

  String _time(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  Widget _section(String title, IconData icon, int count, List<Widget> rows) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
              child: Row(children: [
                Icon(icon, size: 20),
                const SizedBox(width: 8),
                Text(title,
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 16)),
                const SizedBox(width: 8),
                Chip(
                  label: Text('$count'),
                  visualDensity: VisualDensity.compact,
                ),
              ]),
            ),
            if (rows.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 4, 8, 12),
                child: Text('لا شيء هنا اليوم.'),
              )
            else
              ...rows,
          ],
        ),
      ),
    );
  }

  Widget _noteRow(Note n, {String? subtitle}) {
    return ListTile(
      leading: Icon(n.isPinned ? Icons.push_pin : Icons.sticky_note_2_outlined),
      title: Text(n.title.trim().isEmpty ? 'ملاحظة بلا عنوان' : n.title,
          maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: subtitle == null ? null : Text(subtitle),
      trailing: Text(_time(n.updatedAt)),
      onTap: () => _open(n),
    );
  }

  Widget _reminderRow(_Entry e) {
    final subtitle = [
      if (e.reminder != null) reminderRepeatLabel(e.reminder!.repeat),
      if (!e.active) 'موقوف',
    ].join(' • ');
    return Opacity(
      opacity: e.active ? 1 : 0.55,
      child: ListTile(
        leading: Icon(e.active ? Icons.alarm : Icons.alarm_off_outlined),
        title: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: subtitle.isEmpty ? null : Text(subtitle),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(_time(e.time)),
          PopupMenuButton<String>(
            tooltip: 'إدارة التنبيه',
            onSelected: (v) => switch (v) {
              'edit' => _edit(e),
              'toggle' => _toggle(e),
              _ => _delete(e),
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'edit',
                child: ListTile(
                    leading: Icon(Icons.edit_outlined),
                    title: Text('تعديل')),
              ),
              PopupMenuItem(
                value: 'toggle',
                child: ListTile(
                  leading: Icon(e.active
                      ? Icons.notifications_off_outlined
                      : Icons.notifications_active_outlined),
                  title: Text(e.active ? 'إيقاف' : 'تنشيط'),
                ),
              ),
              const PopupMenuItem(
                value: 'delete',
                child: ListTile(
                  leading: Icon(Icons.delete_outline, color: Colors.red),
                  title: Text('حذف', style: TextStyle(color: Colors.red)),
                ),
              ),
            ],
          ),
        ]),
        onTap: e.note == null ? null : () => _open(e.note!),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: gradientAppBar(context, 'ملخص اليوم'),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _section('تنبيهات اليوم', Icons.notifications_outlined,
                      _reminders.length,
                      [for (final e in _reminders) _reminderRow(e)]),
                  _section('المعدّلة اليوم', Icons.edit_note, _edited.length,
                      [for (final n in _edited) _noteRow(n)]),
                  _section('المثبتة', Icons.push_pin_outlined, _pinned.length,
                      [for (final n in _pinned) _noteRow(n)]),
                ],
              ),
            ),
    );
  }
}
