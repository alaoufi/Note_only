import 'package:flutter_test/flutter_test.dart';
import 'package:mudhakkarati/features/security/note_unlock.dart';

void main() {
  test('بوابة الحساسة: الإلغاء والفشل يبقيانها مقفلة', () {
    expect(sensitiveGateAllows(biometricOk: false, pinOk: false), isFalse);
    expect(sensitiveGateAllows(biometricOk: true, pinOk: false), isTrue);
    expect(sensitiveGateAllows(biometricOk: false, pinOk: true), isTrue);
  });
}
