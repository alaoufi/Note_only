import 'package:flutter/material.dart';

import '../../core/l10n/app_strings.dart';
import '../../services/security_service.dart';
import 'pin_entry.dart';

/// يطلب من المستخدم فتح القفل (بصمة ثم رقم سري) لعرض ملاحظة مقفلة.
/// يعيد true عند النجاح.
/// قرار بوابة كلمات المرور والخاصة: لا فتح إلا بنجاح البصمة/رمز الجهاز
/// أو الرقم السري. الإلغاء والفشل يبقيان القسم مقفلًا.
bool sensitiveGateAllows({required bool biometricOk, required bool pinOk}) =>
    biometricOk || pinOk;

Future<bool> ensureUnlocked(BuildContext context) async {
  final sec = SecurityService.instance;

  // بوابة بصمة دائمًا عند دخول كلمات المرور والخاصة، مع بديل رمز الجهاز
  // (biometricOnly: false). لا تُفتح بلا حماية ولو لم يُضبط رقم سري.
  final biometricOk =
      await sec.authenticateBiometric('افتح بالبصمة أو رمز الجهاز');
  if (sensitiveGateAllows(biometricOk: biometricOk, pinOk: false)) {
    return true;
  }

  // بديل أخير: الرقم السري إن كان مضبوطًا. إلغاؤه أو فشله = يبقى مقفلًا.
  if (!await sec.hasPin()) return false;

  if (!context.mounted) return false;

  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
      child: PinEntry(
        title: S.of(ctx).t('unlock_to_view'),
        showBiometric: false,
        onSubmit: (pin) async {
          final ok = await sec.verifyPin(pin);
          if (ok && ctx.mounted) Navigator.pop(ctx, true);
          return ok;
        },
      ),
    ),
  );
  return result ?? false;
}
