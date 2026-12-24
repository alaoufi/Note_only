import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';

import '../../core/l10n/app_strings.dart';
import '../../services/backup_service.dart';
import '../../services/security_service.dart';
import '../../widgets/ui_kit.dart';
import '../home/notes_provider.dart';
import '../sync/cloud_sync_screen.dart';

class BackupScreen extends StatefulWidget {
  const BackupScreen({super.key});

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  bool _busy = false;
  // قسم واحد مفتوح افتراضيًا لتخفيف زحمة البيانات.
  String _openSection = 'recent';

  /// قسم قابل للتمدد والانكماش بملخص سطر واحد عند الانكماش.
  /// فتح قسم يغلق غيره، والمحتوى والوظائف كما هي دون تغيير سلوك.
  Widget _section({
    required String id,
    required IconData icon,
    required String title,
    required String summary,
    required List<Widget> children,
  }) {
    final open = _openSection == id;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: ValueKey('bk-section-$id-$open'),
        initiallyExpanded: open,
        leading: Icon(icon),
        title: Text(title,
            style: Theme.of(context).textTheme.titleSmall),
        subtitle: open
            ? null
            : Text(summary,
                maxLines: 1, overflow: TextOverflow.ellipsis),
        onExpansionChanged: (expanded) =>
            setState(() => _openSection = expanded ? id : ''),
        childrenPadding:
            const EdgeInsets.fromLTRB(12, 0, 12, 12),
        children: children,
      ),
    );
  }

  // حالة النسخ الاحتياطي التلقائي.
  bool _autoEnabled = false;
  int _autoInterval = 1; // 1 = يومي، 7 = أسبوعي
  int _autoCount = 0;

  @override
  void initState() {
    super.initState();
    _loadAuto();
  }

  Future<void> _loadAuto() async {
    final bs = BackupService.instance;
    final enabled = await bs.autoBackupEnabled();
    final interval = await bs.autoBackupIntervalDays();
    final count = (await bs.listAutoBackups()).length;
    if (!mounted) return;
    setState(() {
      _autoEnabled = enabled;
      _autoInterval = interval;
      _autoCount = count;
    });
  }

  Future<String?> _askPassword(String title) async {
    final ctrl = TextEditingController();
    final s = S.of(context);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          decoration: InputDecoration(
            labelText: s.t('backup_password'),
            helperText: s.t('backup_password_hint'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.t('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, ctrl.text),
            child: Text(s.t('ok')),
          ),
        ],
      ),
    );
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  /// إذن البصمة/رمز الجهاز لفتح طبقة الأسرار في النسخة ذات الطبقتين.
  /// النسخة العامة تُستعاد بلا كلمة مرور وبلا بصمة؛ الأسرار فقط هنا.
  Future<bool> _authorizeSecrets() =>
      SecurityService.instance.authenticateBiometric(
          'افتح كلمات المرور والملاحظات الخاصة في النسخة ببصمتك');

  /// بطاقة تعرض تاريخ ووقت آخر العمليات (محلي/مشاركة/Drive/استعادة).
  /// لافتة «حالة الحماية»: تحسب أحدث نسخة (محلي/سحابي/تلقائي) وتُظهر مؤشّرًا
  /// ملوّنًا واضحًا — أهمّ ما يفيد المستخدم: هل بياناته محميّة؟
  Widget _protectionBanner(BuildContext context, List<DateTime?> dates) {
    final s = S.of(context);
    final live = dates.whereType<DateTime>().toList();
    final fresh = live.isEmpty
        ? null
        : live.reduce((a, b) => a.isAfter(b) ? a : b);
    final ageDays =
        fresh == null ? null : DateTime.now().difference(fresh).inDays;
    late final Color c;
    late final IconData ic;
    late final String msg;
    if (fresh == null) {
      c = Colors.red;
      ic = Icons.gpp_bad_outlined;
      msg = s.t('not_protected');
    } else if (ageDays! < 7) {
      c = Colors.green;
      ic = Icons.verified_user_outlined;
      msg = s.t('protected');
    } else if (ageDays < 30) {
      c = Colors.orange;
      ic = Icons.gpp_maybe_outlined;
      msg = s.t('backup_recommended');
    } else {
      c = Colors.red;
      ic = Icons.gpp_bad_outlined;
      msg = s.t('backup_recommended');
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: c.withOpacity(0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.withOpacity(0.4)),
      ),
      child: Row(
        children: [
          Icon(ic, color: c, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(msg,
                    style:
                        TextStyle(fontWeight: FontWeight.bold, color: c)),
                if (fresh != null)
                  Text(
                    '${s.t('last_backup')}: ${DateFormat('yyyy/MM/dd HH:mm').format(fresh)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusCard(BuildContext context) {
    final bs = BackupService.instance;
    String fmt(DateTime? d) =>
        d == null ? '—' : DateFormat('yyyy/MM/dd  HH:mm').format(d);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FutureBuilder<List<DateTime?>>(
              future: Future.wait([
                bs.lastLocalBackup(),
                bs.lastShareBackup(),
                bs.lastRestore(),
                bs.lastAutoBackup(),
              ]),
              builder: (context, snap) {
                final d = snap.data ?? const [null, null, null, null];
                Widget row(IconData i, String label, DateTime? t) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          Icon(i, size: 16, color: Theme.of(context).hintColor),
                          const SizedBox(width: 8),
                          Expanded(child: Text(label)),
                          Text(fmt(t),
                              style: Theme.of(context).textTheme.bodySmall),
                        ],
                      ),
                    );
                return Column(
                  children: [
                    _protectionBanner(context, [d[0], d[1], d[3]]),
                    const SizedBox(height: 8),
                    row(Icons.save_alt, S.of(context).t('bk_local'), d[0]),
                    row(Icons.ios_share, S.of(context).t('bk_cloud'), d[1]),
                    row(Icons.autorenew, S.of(context).t('bk_auto'), d[3]),
                    row(Icons.restore, S.of(context).t('bk_last_restore'), d[2]),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }


  /// بطاقة صحة البيانات: أعداد كل وعاء بتعريف قائمته، ومطابقة «الكل»
  /// الظاهرة بإجمالي غير المحذوفة، وتنبيه نسخة مفقودة/قديمة.
  Widget _dataHealthCard(BuildContext context) {
    final bs = BackupService.instance;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FutureBuilder(
              future: Future.wait<dynamic>(
                  [bs.dataHealth(), bs.latestKnownBackupDate()]),
              builder: (context, snap) {
                if (!snap.hasData) {
                  return const Padding(
                      padding: EdgeInsets.all(8),
                      child: CircularProgressIndicator());
                }
                final h = snap.data![0] as DataHealth;
                final latest = snap.data![1] as DateTime?;
                final fresh = backupFreshness(latest, DateTime.now());
                Widget row(String label, int n) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(children: [
                        Expanded(child: Text(label)),
                        Text('$n',
                            style: const TextStyle(
                                fontWeight: FontWeight.bold)),
                      ]),
                    );
                return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      row('الكل الظاهرة في الرئيسية', h.visible),
                      row('مؤرشفة', h.archived),
                      row('مقفلة (سرية)', h.locked),
                      row('كلمات مرور', h.passwords),
                      row('علاجات', h.treatments),
                      row('في سلة المحذوفات', h.trash),
                      row('تصنيفات', h.categories),
                      row('وسوم', h.tags),
                      row('مرفقات', h.attachments),
                      row('تذكيرات (نشطة ${h.activeReminders})',
                          h.reminders),
                      const Divider(),
                      Text(h.reconciliationLine,
                          style: Theme.of(context).textTheme.bodySmall),
                      const SizedBox(height: 6),
                      Row(children: [
                        Icon(
                            fresh == BackupFreshness.fresh
                                ? Icons.verified_outlined
                                : Icons.warning_amber_outlined,
                            size: 18,
                            color: fresh == BackupFreshness.fresh
                                ? Colors.green
                                : Colors.orange),
                        const SizedBox(width: 6),
                        Expanded(
                            child: Text(switch (fresh) {
                          BackupFreshness.missing =>
                            'لا توجد نسخة احتياطية معروفة — خذ نسخة الآن',
                          BackupFreshness.stale =>
                            'آخر نسخة قديمة (${DateFormat('yyyy/MM/dd').format(latest!)}) — يُنصح بنسخة جديدة',
                          BackupFreshness.fresh =>
                            'آخر نسخة حديثة (${DateFormat('yyyy/MM/dd HH:mm').format(latest!)})',
                        })),
                      ]),
                    ]);
              },
            ),
          ],
        ),
      ),
    );
  }

  /// بطاقة إعدادات النسخ الاحتياطي التلقائي.
  Widget _autoBackupCard(BuildContext context) {
    return Card(
      color: Theme.of(context).colorScheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.autorenew),
              title: Text(S.of(context).t('bk_auto_title')),
              subtitle: Text(_autoEnabled
                  ? '${S.of(context).t('bk_auto_when')} '
                      '${_autoInterval == 1 ? S.of(context).t('bk_daily') : S.of(context).t('bk_weekly')}'
                      ' ($_autoCount)'
                  : S.of(context).t('bk_auto_desc')),
              value: _autoEnabled,
              onChanged: _busy ? null : _toggleAuto,
            ),
            if (_autoEnabled) ...[
              const Divider(height: 1),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  children: [
                    Text(S.of(context).t('bk_frequency')),
                    const SizedBox(width: 12),
                    SegmentedButton<int>(
                      segments: [
                        ButtonSegment(value: 1, label: Text(S.of(context).t('bk_daily'))),
                        ButtonSegment(value: 7, label: Text(S.of(context).t('bk_weekly'))),
                      ],
                      selected: {_autoInterval},
                      onSelectionChanged: _busy
                          ? null
                          : (sel) => _setAutoInterval(sel.first),
                    ),
                  ],
                ),
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.play_circle_outline),
                title: Text(S.of(context).t('bk_create_now')),
                onTap: _busy ? null : _runAutoNow,
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.settings_backup_restore),
                title: Text(S.of(context).t('bk_restore_auto')),
                subtitle: Text('${S.of(context).t('bk_saved_count')}: $_autoCount'),
                onTap: _busy ? null : _restoreFromAuto,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Text(
                  S.of(context).t('bk_auto_note'),
                  style: const TextStyle(fontSize: 11),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }


  /// حوار مقارنة أعداد النسخة بالحالية قبل الاستعادة. يعيد true عند الموافقة.
  Future<bool> _confirmCompare({
    required BackupManifest? backup,
    required int backupAttachments,
    required DateTime? backupDate,
  }) async {
    final bs = BackupService.instance;
    final current = await bs.currentManifest();
    if (!mounted) return false;
    String row(String label, int? b, int c) {
      if (b == null) return '$label: النسخة غير معروفة (نسخة قديمة بلا وسم) — الحالية $c';
      final diff = b - c;
      final sign = diff > 0 ? '+$diff' : '$diff';
      return '$label: النسخة $b — الحالية $c (الفرق $sign)';
    }
    final dateStr = backupDate == null
        ? 'غير معروف'
        : DateFormat('yyyy/MM/dd HH:mm').format(backupDate);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('مقارنة قبل الاستعادة'),
        content: Text(
          'تاريخ أخذ النسخة: $dateStr\n\n'
          '${row('الملاحظات', backup?.notes, current.notes)}\n'
          '${row('التصنيفات', backup?.categories, current.categories)}\n'
          '${row('الوسوم', backup?.tags, current.tags)}\n'
          '${row('المرفقات', backup?.attachments ?? backupAttachments, current.attachments)}\n\n'
          'الاستعادة تستبدل البيانات الحالية ببيانات النسخة. '
          'قبلها تُؤخذ نسخة «قبل الاستعادة» مؤرخة من الحالية احتياطًا.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('استعادة')),
        ],
      ),
    );
    return ok == true;
  }

  /// بطاقة النسخ الاحتياطية الموجودة، مرتبة بتاريخ الأخذ من الوسم الداخلي.
  Widget _knownBackupsCard(BuildContext context) {
    final bs = BackupService.instance;
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FutureBuilder(
              future: bs.listKnownBackups(),
              builder: (context, snap) {
                final items = snap.data ?? const [];
                if (items.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Text('لا نسخ محفوظة داخل التطبيق بعد'),
                  );
                }
                return Column(
                  children: [
                    for (final it in items)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.history, size: 18),
                        title: Text(
                            '${DateFormat('yyyy/MM/dd HH:mm').format(it.date)}'
                            '${it.manifest != null ? ' — ${it.manifest!.kindLabel}' : ' — بلا وسم (قديمة)'}'),
                        subtitle: Text(it.manifest == null
                            ? it.file.path.split('/').last
                            : 'ملاحظات ${it.manifest!.notes} · تصنيفات ${it.manifest!.categories} · وسوم ${it.manifest!.tags} · مرفقات ${it.manifest!.attachments}'),
                        onTap: _busy ? null : () => _restoreKnown(it.file, it.manifest),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _restoreKnown(File file, BackupManifest? manifest) async {
    final bs = BackupService.instance;
    final isPreRestore = manifest?.kind == 'pre-restore' ||
        file.path.contains('pre_restore') ||
        file.path.contains('قبل_الاستعادة');
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    final info = await bs.inspectBackup(bytes);
    final ok = await _confirmCompare(
      backup: manifest ?? info.manifest,
      backupAttachments: manifest?.attachments ?? info.attachments,
      backupDate: manifest?.createdAt ??
          info.manifest?.createdAt ??
          file.statSync().modified,
    );
    if (!ok || !mounted) return;
    BackupResult r;
    if (info.twoLayer) {
      // بلا كلمة مرور؛ البصمة لطبقة الأسرار فقط.
      final authorized =
          info.hasSecrets ? await _authorizeSecrets() : false;
      if (!mounted) return;
      setState(() => _busy = true);
      r = await bs.restoreBackupBytes(bytes,
          secretsAuthorized: authorized);
    } else if (isPreRestore && file.path.contains('pre_restore')) {
      setState(() => _busy = true);
      r = await bs.undoLastRestore();
    } else if (manifest?.kind == 'auto' ||
        manifest?.kind == 'silent' ||
        manifest?.kind == 'parallel' ||
        isPreRestore) {
      // نسخة قديمة تلقائية/قبل-الاستعادة: كلمتها داخلية.
      setState(() => _busy = true);
      r = isPreRestore
          ? await bs.restoreBackupBytes(bytes,
              legacyPassword: await _dbKey())
          : await bs.restoreAutoBackup(file);
    } else {
      // نسخة قديمة يدوية: تُقرأ بكلمة مرورها.
      final pwd = await _askPassword('استعادة نسخة قديمة بكلمة مرورها');
      if (pwd == null || pwd.isEmpty) return;
      setState(() => _busy = true);
      r = await bs.restoreBackupBytes(bytes, legacyPassword: pwd);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    _toast(r.message);
    if (r.success) {
      await context.read<NotesProvider>().init();
      if (mounted) _showRestoreUndo();
    }
  }

  Future<String> _dbKey() async {
    // مفتاح قاعدة الجهاز هو كلمة مرور نسخ «قبل الاستعادة».
    return BackupService.instance.preRestorePassword();
  }

  Future<void> _export() async {
    final s = S.of(context);
    // اسم قابل للتعديل، والمكان يختاره من منتقي النظام في الخطوة التالية.
    final nameCtrl = TextEditingController(
        text:
            'Mulahazat_${DateFormat('yyyy-MM-dd_HHmm').format(DateTime.now())}');
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('اسم ملف النسخة'),
        content: TextField(
          controller: nameCtrl,
          decoration: const InputDecoration(
              labelText: 'الاسم', helperText: 'ثم تختار مكان الحفظ من النظام'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.t('cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(context, nameCtrl.text),
              child: const Text('التالي')),
        ],
      ),
    );
    if (name == null || !mounted) return;
    // بلا كلمة مرور نهائيًا: العامة مفتوحة والأسرار مشفّرة بمفتاح الجهاز.
    setState(() => _busy = true);
    final result =
        await BackupService.instance.exportBackup(fileName: name);
    setState(() => _busy = false);
    _toast(result.message);
  }

  /// بعد أي استعادة ناجحة: إشعار يتيح **التراجع** فورًا (يرجع لقطة ما-قبل-الاستعادة).
  void _showRestoreUndo() {
    final s = S.of(context);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: const Duration(seconds: 8),
      content: Text(s.t('restore_done')),
      action: SnackBarAction(
        label: s.t('undo_restore'),
        onPressed: () async {
          final authorized = await _authorizeSecrets();
          if (!mounted) return;
          setState(() => _busy = true);
          final r = await BackupService.instance
              .undoLastRestore(secretsAuthorized: authorized);
          if (!mounted) return;
          setState(() => _busy = false);
          _toast(r.message);
          if (r.success) {
            await context.read<NotesProvider>().init();
          }
        },
      ),
    ));
  }





  /// أداة تحقق خارجية: اختيار ملف نسخة وفحصه كاملًا (وسم/أعداد/فك تشفير/
  /// قاعدة/مفتاح خزنة) ومقارنته بالحالية — تقرير فقط، بلا أي استعادة
  /// وبلا لمس البيانات.
  Future<void> _verifyBackup() async {
    final bs = BackupService.instance;
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: 'اختر ملف النسخة للتحقق (دون استعادة)',
      type: FileType.any,
    );
    final path = picked?.files.single.path;
    if (path == null) return;
    final bytes = await File(path).readAsBytes();
    if (!mounted) return;
    var info = await bs.inspectBackup(bytes);
    if (info.needsLegacyPassword) {
      // نسخة قديمة فقط تُفحص بكلمة مرورها.
      final pwd = await _askPassword('فحص نسخة قديمة بكلمة مرورها');
      if (pwd == null || pwd.isEmpty) return;
      info = await bs.inspectBackup(bytes, legacyPassword: pwd);
    }
    if (!mounted) return;
    setState(() => _busy = true);
    final current = await bs.currentManifest();
    if (!mounted) return;
    setState(() => _busy = false);
    String yn(bool b) => b ? 'موجود ✓' : 'غير موجود ✗';
    final m = info.manifest;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('تقرير فحص النسخة (دون استعادة)'),
        content: SingleChildScrollView(
          child: Text(
            'الصيغة: ${info.twoLayer ? 'ذات طبقتين بلا كلمة مرور (الأسرار مشفّرة بمفتاح الجهاز وتُفتح بالبصمة)' : 'قديمة مشفّرة بكلمة مرور'}\n'
            'فك التشفير: ${info.decryptOk ? 'سليم ✓' : 'فشل ✗ (كلمة مرور خاطئة أو ملف تالف)'}\n'
            'الوسم الداخلي: ${m == null ? 'لا يوجد (نسخة قديمة)' : '${m.kindLabel} — ${DateFormat('yyyy/MM/dd HH:mm').format(m.createdAt)}'}\n'
            'قاعدة البيانات: ${yn(info.hasDb)}\n'
            'مفتاح القاعدة داخل الملف: ${info.twoLayer ? 'لا يوجد بالتصميم ✓' : yn(info.hasDbKey)}\n'
            'طبقة الأسرار (كلمات المرور والخاصة): ${yn(info.hasSecrets)}\n'
            'الإعدادات: ${yn(info.hasSettings)}\n'
            'المرفقات داخل النسخة: ${info.attachments}\n\n'
            'المقارنة بالحالية:\n'
            'ملاحظات: النسخة ${m?.notes ?? '؟'} — الحالية ${current.notes}\n'
            'تصنيفات: النسخة ${m?.categories ?? '؟'} — الحالية ${current.categories}\n'
            'وسوم: النسخة ${m?.tags ?? '؟'} — الحالية ${current.tags}\n'
            'مرفقات: النسخة ${m?.attachments ?? info.attachments} — الحالية ${current.attachments}\n\n'
            'لم تُمسّ أي بيانات؛ هذا فحص فقط.',
          ),
        ),
        actions: [
          FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('حسنًا')),
        ],
      ),
    );
  }

  Future<void> _import() async {
    final bs = BackupService.instance;
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: 'اختر ملف النسخة الاحتياطية',
      type: FileType.any,
    );
    final path = picked?.files.single.path;
    if (path == null) return;
    final bytes = await File(path).readAsBytes();
    if (!mounted) return;
    var info = await bs.inspectBackup(bytes);
    String? legacyPwd;
    if (info.needsLegacyPassword) {
      // نسخة قديمة فقط تُستعاد بكلمة مرورها.
      legacyPwd = await _askPassword('استعادة نسخة قديمة بكلمة مرورها');
      if (legacyPwd == null || legacyPwd.isEmpty) return;
      info = await bs.inspectBackup(bytes, legacyPassword: legacyPwd);
    }
    if (!mounted) return;
    if (!info.ok) {
      _toast('الملف تالف أو كلمة المرور خاطئة');
      return;
    }
    final manifest = info.manifest;
    final ok = await _confirmCompare(
      backup: manifest,
      backupAttachments: info.attachments,
      backupDate: manifest?.createdAt,
    );
    if (!ok || !mounted) return;

    // العامة بلا كلمة مرور؛ البصمة لطبقة الأسرار فقط.
    final authorized =
        info.hasSecrets && info.twoLayer ? await _authorizeSecrets() : false;
    if (!mounted) return;
    setState(() => _busy = true);
    final result = await bs.restoreBackupBytes(bytes,
        legacyPassword: legacyPwd, secretsAuthorized: authorized);
    if (!mounted) return;
    setState(() => _busy = false);
    _toast(result.message);
    if (result.success) {
      await context.read<NotesProvider>().init();
      if (mounted) _showRestoreUndo();
    }
  }

  Future<void> _shareToCloud() async {
    // بلا كلمة مرور نهائيًا.
    setState(() => _busy = true);
    final result = await BackupService.instance.shareBackupToCloud();
    setState(() => _busy = false);
    _toast(result.message);
  }

  // ---- النسخ الاحتياطي التلقائي ----

  Future<void> _toggleAuto(bool value) async {
    final bs = BackupService.instance;
    if (!value) {
      await bs.setAutoBackupEnabled(false);
      setState(() => _autoEnabled = false);
      _toast(S.of(context).t('bk_auto_stopped'));
      return;
    }

    // النسخ بلا كلمة مرور نهائيًا؛ التفعيل مباشر.
    await bs.setAutoBackupEnabled(true);
    if (!mounted) return;
    setState(() {
      _autoEnabled = true;
    });

    // تشغيل أول نسخة فورًا حتى لا ينتظر المستخدم حلول الموعد.
    setState(() => _busy = true);
    final r = await bs.runAutoBackup();
    setState(() => _busy = false);
    await _loadAuto();
    _toast(r.message);
  }

  Future<void> _setAutoInterval(int days) async {
    await BackupService.instance.setAutoBackupIntervalDays(days);
    setState(() => _autoInterval = days);
  }

  Future<void> _runAutoNow() async {
    setState(() => _busy = true);
    final r = await BackupService.instance.runAutoBackup();
    setState(() => _busy = false);
    await _loadAuto();
    _toast(r.message);
  }

  Future<void> _restoreFromAuto() async {
    final bs = BackupService.instance;
    final files = await bs.listAutoBackups();
    if (!mounted) return;
    if (files.isEmpty) {
      _toast(S.of(context).t('bk_no_auto'));
      return;
    }

    final chosen = await showDialog<File>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(S.of(context).t('bk_restore_auto')),
        children: [
          for (final f in files)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, f),
              child: Row(
                children: [
                  const Icon(Icons.history, size: 18),
                  const SizedBox(width: 10),
                  Expanded(child: Text(_autoBackupLabel(f))),
                ],
              ),
            ),
        ],
      ),
    );
    if (chosen == null) return;
    await _restoreKnown(chosen, bs.readManifest(await chosen.readAsBytes()));
  }

  /// عنوان مقروء لملف نسخة تلقائية (يوم الأسبوع المترجم + وقت آخر تعديل).
  String _autoBackupLabel(File f) {
    final m = f.statSync().modified;
    return DateFormat('EEEE  yyyy/MM/dd  HH:mm').format(m);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: gradientAppBar(
          context,
          s.t('backup'),
          bottom: TabBar(tabs: [
            Tab(
                icon: const Icon(Icons.save_outlined),
                text: S.of(context).t('bk_tab_backup')),
            Tab(
                icon: const Icon(Icons.cloud_sync),
                text: S.of(context).t('cloud_sync')),
          ]),
        ),
        body: TabBarView(children: [
          Stack(
            children: [
              ListView(
                padding: const EdgeInsets.all(16),
            children: [
              _section(
                id: 'recent',
                icon: Icons.history,
                title: 'آخر النسخ',
                summary: 'محلي · سحابي · تلقائي · آخر استعادة',
                children: [_statusCard(context)],
              ),
              const SizedBox(height: 8),
              _section(
                id: 'health',
                icon: Icons.monitor_heart_outlined,
                title: 'صحة البيانات',
                summary: 'أعداد كل وعاء ومطابقتها وحداثة آخر نسخة',
                children: [_dataHealthCard(context)],
              ),
              const SizedBox(height: 8),
              _section(
                id: 'known',
                icon: Icons.inventory_2_outlined,
                title: 'النسخ الاحتياطية الموجودة',
                summary: 'مرتبة بتاريخ الأخذ من الوسم الداخلي',
                children: [_knownBackupsCard(context)],
              ),
              const SizedBox(height: 8),
              _section(
                id: 'auto',
                icon: Icons.autorenew,
                title: 'نسخ احتياطي تلقائي',
                summary: _autoEnabled
                    ? 'مفعّل · ${_autoInterval == 1 ? 'يومي' : 'أسبوعي'} · $_autoCount نسخة محفوظة'
                    : 'موقوف · فعّله لحماية صامتة بعد التعديل',
                children: [_autoBackupCard(context)],
              ),
              const SizedBox(height: 8),
              _section(
                id: 'actions',
                icon: Icons.save_outlined,
                title: 'إنشاء ومشاركة واستعادة',
                summary: 'نسخة يدوية · مشاركة سحابية · استيراد · تحقق',
                children: [
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.upload_file),
                      title: Text(s.t('export_backup')),
                      subtitle: Text(S.of(context).t('bk_export_desc')),
                      onTap: _busy ? null : _export,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Card(
                    color: Theme.of(context).colorScheme.primaryContainer,
                    child: ListTile(
                      leading: const Icon(Icons.cloud_upload_outlined),
                      title: Text(S.of(context).t('bk_share_cloud')),
                      subtitle: const Text(
                          'مشاركة ملف النسخة الشاملة عبر نظام المشاركة — اختر سحابة هواوي (يدويًا دون تسجيل داخل التطبيق) أو Google Drive أو أي تطبيق'),
                      onTap: _busy ? null : _shareToCloud,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.download),
                      title: Text(s.t('import_backup')),
                      subtitle: Text(S.of(context).t('bk_import_desc')),
                      onTap: _busy ? null : _import,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.verified_outlined),
                      title: Text(S.of(context).t('bk_verify')),
                      subtitle: const Text('فحص ملف نسخة ومقارنته بالحالية — تقرير دون استعادة ودون لمس البيانات'),
                      onTap: _busy ? null : _verifyBackup,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  S.of(context).t('bk_footer'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
              if (_busy)
                Container(
                  color: Colors.black26,
                  child: const Center(child: CircularProgressIndicator()),
                ),
            ],
          ),
          const CloudSyncScreen(embedded: true),
        ]),
      ),
    );
  }
}
