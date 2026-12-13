import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdk_activator/main.dart';
void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('rejects a private key that does not match the app key', (t) async {
    const ch = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async => null);
    await t.pumpWidget(const ActivatorApp());
    await t.enterText(find.byType(TextField).at(0), 'AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA=');
    await t.enterText(find.byType(TextField).at(1), 'yhza-f9q4-n3y3-glem');
    await t.tap(find.text('ولّد رمز التفعيل'));
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 500)));
    await t.pumpAndSettle();
    // مفتاح تجريبي لا يطابق مفتاح مذكراتي ⇒ يجب أن يرفضه المولّد بدل إنتاج رمز لن يُقبل.
    expect(find.textContaining('لا يطابق'), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);
  });
}
