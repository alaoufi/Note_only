import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mudhakkarati/core/l10n/app_strings.dart';
import 'package:mudhakkarati/widgets/type_picker_sheet.dart';

void main() {
  testWidgets('شبكة اختيار النوع لا تفيض بخط كبير وشاشة صغيرة',
      (tester) async {
    tester.view.physicalSize = const Size(320, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar')],
        localizationsDelegates: const [
          SDelegate(),
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.6)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => showTypePicker(context),
              child: const Text('افتح'),
            ),
          ),
        ),
      ),
    );
    // مندوبو الترجمة يحمّلون بشكل غير متزامن؛ بدون الاستقرار لا يظهر الزر بعد.
    await tester.pumpAndSettle();
    await tester.tap(find.text('افتح'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
