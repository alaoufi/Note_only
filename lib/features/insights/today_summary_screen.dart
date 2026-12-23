import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/database/app_database.dart';
import '../../data/models/note.dart';
import '../../data/repositories/reminder_repository.dart';
import '../../services/security_service.dart';
import '../../widgets/ui_kit.dart';
import '../editor/note_editor_screen.dart';
import '../home/notes_provider.dart';
import '../security/note_unlock.dart';
import 'today_summary_logic.dart';

/// ملخص اليوم في شاشة واحدة: تنبيهات اليوم، المعدّلة اليوم، المثبتة.
/// عدد كل قسم هو طول قائمته المعروضة نفسها.
class TodaySummaryScreen extends StatefulWidget {
  const TodaySummaryScreen({super.key});

  @override
  State<TodaySummaryScreen> createState() => _TodaySummaryScreenState();
}

class _TodaySummaryScreenState extends State<TodaySummaryScreen> {
  bool _loading = true;
  List<({String title, DateTime time, Note? note})> _reminders = [];
  List<Note> _edited = [];
  List<Note> _pinned = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final provider = context.read<NotesProvider>();
    final today = DateTime.now();
    final all = await provider.notes.getNotes();
    final visibleById = {for (final n in all) if (n.id != null) n.id!: n};
    final reminders =
        await ReminderRepository(AppDatabase.instance).getUpcoming();
    final entries = <({String title, DateTime time, Note? note})>[];
    for (final r in reminders) {
      if (!reminderOccursOn(r, today)) continue;
      if (r.noteId == null) {
        entries.add((
          title: (r.title == null || r.title!.trim().isEmpty)
              ? 'تنبيه'
              : r.title!,
          time: r.time,
          note: null,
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
                      _reminders.length, [
                    for (final e in _reminders)
                      ListTile(
                        leading: const Icon(Icons.alarm),
                        title: Text(e.title,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: Text(_time(e.time)),
                        onTap: e.note == null ? null : () => _open(e.note!),
                      ),
                  ]),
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
