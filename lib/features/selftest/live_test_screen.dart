import 'package:flutter/material.dart';

import '../../services/security_service.dart';
import 'live_test_engine.dart';

/// شاشة «الاختبار الحي»: تشغّل سيناريوهات استقرار ببيانات تجريبية
/// معزولة تمامًا عن بيانات المستخدم، وتعرض تقدمًا ونتيجة كل اختبار
/// بالأرقام، ثم تنظّف بيانات الاختبار وتؤكد عودة النسخة نظيفة.
class LiveTestScreen extends StatefulWidget {
  const LiveTestScreen({super.key});

  @override
  State<LiveTestScreen> createState() => _LiveTestScreenState();
}

class _LiveTestScreenState extends State<LiveTestScreen> {
  final List<LiveTestResult> _results = [];
  bool _running = false;
  bool _done = false;
  bool _confirmedExternal = false;

  Future<void> _start() async {
    setState(() {
      _running = true;
      _done = false;
      _results.clear();
    });
    await LiveTestEngine().run((r) {
      if (mounted) setState(() => _results.add(r));
    });
    // المرحلة الثانية الأقوى على بيانات التجريبية الحية.
    await LiveTestEngine().runLiveStage(
      confirmedExternalBackup: _confirmedExternal,
      authorizeSecrets: () => SecurityService.instance
          .authenticateBiometric('افتح أسرار النسخة ببصمتك لإتمام الاختبار الحي'),
      onResult: (r) {
        if (mounted) setState(() => _results.add(r));
      },
    );
    if (mounted) {
      setState(() {
        _running = false;
        _done = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final passed = _results.where((r) => r.passed).length;
    final failed = _results.length - passed;
    final totalMs = _results.fold<int>(0, (a, r) => a + r.millis);
    return Scaffold(
      appBar: AppBar(title: const Text('الاختبار الحي')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'يجرّب التطبيق بنفسه ببيانات تجريبية معزولة تمامًا عن بياناتك: '
                'آلاف الملاحظات، النسخ والاستعادة، البحث والفلاتر، التنبيهات، '
                'كلمات المرور والبصمة منطقيًا. بعد الانتهاء تُحذف بيانات '
                'الاختبار تلقائيًا وتعود النسخة نظيفة دون مساس ببياناتك.',
              ),
            ),
          ),
          const SizedBox(height: 12),
          CheckboxListTile(
            value: _confirmedExternal,
            onChanged: _running
                ? null
                : (v) => setState(() => _confirmedExternal = v ?? false),
            title: const Text(
                'أؤكد وجود نسخة احتياطية شاملة محفوظة خارج التطبيق'),
            subtitle: const Text(
                'شرط للمرحلة الثانية على بيانات التجريبية الحية. '
                'سيأخذ التطبيق نسخة «قبل الاختبار» مؤرخة، وعند أي فشل يستعيدها. '
                'التطبيق الحالي الأصلي لا يُمس أبدًا.'),
          ),
          FilledButton.icon(
            onPressed: _running ? null : _start,
            icon: _running
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.play_arrow),
            label: Text(_running ? 'جارٍ الاختبار…' : 'ابدأ الاختبار الحي بمرحلتيه'),
          ),
          if (_results.isNotEmpty) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: _done ? 1 : null,
            ),
            const SizedBox(height: 8),
            Text(
              'الناجح $passed • الفاشل $failed • الزمن الكلي ${(totalMs / 1000).toStringAsFixed(1)} ثانية',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
          ],
          for (final r in _results)
            Card(
              child: ListTile(
                leading: Icon(
                  r.passed ? Icons.check_circle : Icons.error,
                  color: r.passed ? Colors.green : Colors.red,
                ),
                title: Text(r.name),
                subtitle: Text(r.detail),
                trailing: Text('${r.millis}ms'),
              ),
            ),
          if (_done)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                failed == 0
                    ? 'اكتمل الاختبار الحي بنجاح كامل، والنسخة نظيفة جاهزة للاعتماد.'
                    : 'اكتمل مع $failed فشلًا يحتاج إصلاحًا قبل الاعتماد.',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: failed == 0 ? Colors.green : Colors.red,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
