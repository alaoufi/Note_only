// مولّد تفعيل «مذكراتي» — نظام UNI3 (يطابق lib/services/license_service.dart).
// الرمز = Base32( المدّة(2 بايت) + Ed25519_sign("UNI3|deviceId|duration") ).
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

// المفاتيح العامّة التي يقبلها تطبيق «مذكراتي» (_publicKeysB64 في license_service.dart).
const _acceptedPublicKeys = [
  'W5Kc9hRB7lb9xSh/VqdR4T8GT6VaDznEwYQgXZpLZz0=',
  'FdSg3lnd/PhhJxdRMbvWlZwNb2nEsudh7cDckNvmsKw=',
];
// المفتاح الخاص يُدمج وقت البناء فقط ولا يُلتزم في المستودع:
//   flutter build apk --release --dart-define=OWNER_SEED=<المفتاح الخاص>
// عند دمجه يكفي إدخال رقم الجهاز؛ وإن غاب تظهر خانة المفتاح للّصق اليدوي.
const _embeddedSeed = String.fromEnvironment('OWNER_SEED');
bool get _hasEmbeddedSeed => _embeddedSeed.isNotEmpty;
const _prefix = 'UNI3';
const _b32 = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const _storeKey = 'owner_seed';

void main() => runApp(const ActivatorApp());

class ActivatorApp extends StatelessWidget {
  const ActivatorApp({super.key});

  @override
  Widget build(BuildContext context) {
    const brand = Color(0xFF0F6B57);
    return MaterialApp(
      title: 'مولّد تفعيل مذكراتي',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(colorSchemeSeed: brand, useMaterial3: true),
      darkTheme: ThemeData(
          colorSchemeSeed: brand,
          brightness: Brightness.dark,
          useMaterial3: true),
      home: const GeneratorScreen(),
    );
  }
}

class GeneratorScreen extends StatefulWidget {
  const GeneratorScreen({super.key});

  @override
  State<GeneratorScreen> createState() => _GeneratorScreenState();
}

class _GeneratorScreenState extends State<GeneratorScreen> {
  final _key = TextEditingController();
  final _dev = TextEditingController();
  final _days = TextEditingController();
  final _storage = const FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true));

  bool _hideKey = true;
  bool _remember = false;
  bool _busy = false;
  String _duration = '0';
  String? _error;
  String? _code;
  String? _summary;

  @override
  void initState() {
    super.initState();
    _loadSaved();
  }

  Future<void> _loadSaved() async {
    try {
      final saved = await _storage.read(key: _storeKey);
      if (saved != null && saved.isNotEmpty && mounted) {
        setState(() {
          _key.text = saved;
          _remember = true;
        });
      }
    } catch (_) {}
  }

  static List<int> _parseSeed(String input) {
    final t = input.trim();
    final hex = t.toLowerCase().replaceAll(RegExp(r'[^0-9a-f]'), '');
    if (RegExp(r'^[0-9a-fA-F\s]+$').hasMatch(t) && hex.length == 64) {
      return [
        for (var i = 0; i < 64; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16)
      ];
    }
    final raw = base64Decode(t.replaceAll(RegExp(r'\s'), ''));
    if (raw.length == 32) return raw;
    if (raw.length == 64) return raw.sublist(0, 32);
    throw const FormatException('len');
  }

  static String _base32(List<int> bytes) {
    var bits = 0, value = 0;
    final out = StringBuffer();
    for (final b in bytes) {
      value = (value << 8) | b;
      bits += 8;
      while (bits >= 5) {
        out.write(_b32[(value >> (bits - 5)) & 31]);
        bits -= 5;
      }
      value &= (1 << bits) - 1;
    }
    if (bits > 0) out.write(_b32[(value << (5 - bits)) & 31]);
    return out.toString();
  }

  static bool _eq(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var r = 0;
    for (var i = 0; i < a.length; i++) {
      r |= a[i] ^ b[i];
    }
    return r == 0;
  }

  void _fail(String m) => setState(() {
        _error = m;
        _code = null;
        _busy = false;
      });

  Future<void> _generate() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });

    List<int> seed;
    try {
      seed = _parseSeed(_hasEmbeddedSeed ? _embeddedSeed : _key.text);
    } catch (_) {
      return _fail(
          'المفتاح الخاص غير صحيح. الصقه كاملًا كما هو (Base64 أو 64 خانة Hex).');
    }

    final dev = _dev.text.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (dev.length != 16) {
      return _fail(
          'رقم الجهاز يجب أن يكون 16 حرفًا ورقمًا (مثل YHZA-F9Q4-N3Y3-GLEM).');
    }
    for (final ch in dev.split('')) {
      if (!_b32.contains(ch)) {
        return _fail('رقم الجهاز فيه حرف غير صالح: «$ch». راجعه من شاشة التفعيل.');
      }
    }

    final days =
        _duration == 'custom' ? int.tryParse(_days.text.trim()) : int.parse(_duration);
    if (days == null || days < 0 || days > 65535) {
      return _fail('عدد الأيام غير صحيح.');
    }

    final ed = Ed25519();
    final kp = await ed.newKeyPairFromSeed(seed);
    final pub = await kp.extractPublicKey();
    if (!_acceptedPublicKeys.any((k) => _eq(pub.bytes, base64Decode(k)))) {
      return _fail(
          'هذا المفتاح لا يطابق مفتاح تطبيق «مذكراتي»، فالرموز الناتجة منه سترفض.');
    }

    final msg = utf8.encode('$_prefix|$dev|$days');
    final sig = await ed.sign(msg, keyPair: kp);
    if (!await ed.verify(msg, signature: sig)) {
      return _fail('تعذّر التحقق من الرمز. أعد المحاولة.');
    }

    final packet = Uint8List(66)
      ..[0] = (days >> 8) & 0xff
      ..[1] = days & 0xff
      ..setRange(2, 66, sig.bytes);
    final code = _base32(packet);
    final pretty = [
      for (var i = 0; i < code.length; i += 5)
        code.substring(i, i + 5 > code.length ? code.length : i + 5)
    ].join('-');

    try {
      if (_hasEmbeddedSeed) {
        // لا حاجة لحفظ شيء: المفتاح مدمج.
      } else if (_remember) {
        await _storage.write(key: _storeKey, value: _key.text.trim());
      } else {
        await _storage.delete(key: _storeKey);
      }
    } catch (_) {}

    final prettyDev = [for (var i = 0; i < 16; i += 4) dev.substring(i, i + 4)].join('-');
    setState(() {
      _busy = false;
      _code = pretty;
      _summary =
          'الرمز لجهاز $prettyDev — ${days == 0 ? 'تفعيل دائم' : 'صالح $days يومًا من لحظة التفعيل'}.';
    });
  }

  Future<void> _pasteInto(TextEditingController c) async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    if (d?.text != null) setState(() => c.text = d!.text!.trim());
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    const mono = TextStyle(fontFamily: 'monospace', letterSpacing: .5);
    return Scaffold(
      appBar: AppBar(title: const Text('مولّد تفعيل «مذكراتي»')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('يعمل دون إنترنت. المفتاح لا يغادر جوالك.',
                style: TextStyle(color: cs.onSurfaceVariant)),
            const SizedBox(height: 16),
            if (!_hasEmbeddedSeed) ...[
            TextField(
              controller: _key,
              obscureText: _hideKey,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              enableSuggestions: false,
              style: mono,
              decoration: InputDecoration(
                labelText: 'المفتاح الخاص',
                border: const OutlineInputBorder(),
                suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                      tooltip: 'لصق',
                      icon: const Icon(Icons.content_paste),
                      onPressed: () => _pasteInto(_key)),
                  IconButton(
                      tooltip: _hideKey ? 'إظهار' : 'إخفاء',
                      icon: Icon(_hideKey ? Icons.visibility : Icons.visibility_off),
                      onPressed: () => setState(() => _hideKey = !_hideKey)),
                ]),
              ),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _remember,
              onChanged: (v) => setState(() => _remember = v ?? false),
              title: const Text('تذكّر المفتاح على هذا الجوال (مشفّر)'),
            ),
            ],
            const SizedBox(height: 4),
            TextField(
              controller: _dev,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.characters,
              style: mono,
              decoration: InputDecoration(
                labelText: 'رقم الجهاز',
                hintText: 'XXXX-XXXX-XXXX-XXXX',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                    tooltip: 'لصق',
                    icon: const Icon(Icons.content_paste),
                    onPressed: () => _pasteInto(_dev)),
              ),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              value: _duration,
              decoration: const InputDecoration(
                  labelText: 'مدة التفعيل', border: OutlineInputBorder()),
              items: const [
                DropdownMenuItem(value: '0', child: Text('دائم')),
                DropdownMenuItem(value: '30', child: Text('30 يومًا')),
                DropdownMenuItem(value: '90', child: Text('90 يومًا')),
                DropdownMenuItem(value: '180', child: Text('180 يومًا')),
                DropdownMenuItem(value: '365', child: Text('سنة')),
                DropdownMenuItem(value: 'custom', child: Text('عدد أيام آخر…')),
              ],
              onChanged: (v) => setState(() => _duration = v ?? '0'),
            ),
            if (_duration == 'custom') ...[
              const SizedBox(height: 12),
              TextField(
                controller: _days,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'عدد الأيام', border: OutlineInputBorder()),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _busy ? null : _generate,
              icon: const Icon(Icons.key),
              label: const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('ولّد رمز التفعيل', style: TextStyle(fontSize: 17)),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                    color: cs.errorContainer,
                    borderRadius: BorderRadius.circular(10)),
                child: Text(_error!, style: TextStyle(color: cs.onErrorContainer)),
              ),
            ],
            if (_code != null) ...[
              const SizedBox(height: 20),
              const Text('رمز التفعيل',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10)),
                child: SelectableText(_code!,
                    textDirection: TextDirection.ltr, style: mono),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: _code!));
                  ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('تم نسخ الرمز')));
                },
                icon: const Icon(Icons.copy),
                label: const Text('نسخ الرمز'),
              ),
              const SizedBox(height: 8),
              Text(_summary ?? '', style: TextStyle(color: cs.primary)),
            ],
          ],
        ),
      ),
    );
  }
}
