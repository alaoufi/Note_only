import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mudhakkarati/core/l10n/app_strings.dart';
import 'package:mudhakkarati/features/help/user_guide_screen.dart';
import 'package:mudhakkarati/widgets/app_drawer.dart';

void main() {
  testWidgets(
      'الرجوع من صفحة فُتحت من القائمة الجانبية يعود للقائمة، '
      'والاختبار الحي مخفي منها', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('ar'),
        supportedLocales: [Locale('ar')],
        localizationsDelegates: [
          SDelegate(),
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(drawer: AppDrawer(), body: Text('الرئيسية')),
      ),
    );
    await tester.pumpAndSettle();

    final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold));
    scaffold.openDrawer();
    await tester.pumpAndSettle();

    // الاختبار الحي مخفي من القوائم (كوده باقٍ داخليًا).
    expect(find.text('الاختبار الحي'), findsNothing);

    // افتح صفحة من القائمة، ثم ارجع بسهم الرجوع في شريطها.
    await tester.tap(find.text(const S(Locale('ar')).t('user_guide')));
    await tester.pumpAndSettle();
    expect(find.byType(UserGuideScreen), findsOneWidget);

    // زر رجوع النظام: خطوة واحدة للخلف، إلى القائمة لا للرئيسية.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(UserGuideScreen), findsNothing);

    // عدنا للقائمة الجانبية نفسها، لا للرئيسية وحدها.
    expect(find.text(const S(Locale('ar')).t('user_guide')), findsOneWidget);
    expect(scaffold.isDrawerOpen, isTrue);
  });
}
