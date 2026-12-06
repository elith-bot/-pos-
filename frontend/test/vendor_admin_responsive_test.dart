import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starter_app/admin_main.dart';

void main() {
  testWidgets('admin sign-in and the customer form fit a phone and desktop', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final width in [320.0, 1200.0]) {
      tester.view.physicalSize = Size(width, 720);
      await tester.pumpWidget(const VendorAdmin());
      expect(find.text('دخول'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: CustomerForm(onlineAvailable: true)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('اسم الزبون'), findsOneWidget);
      final customer = find.text('معلومات الزبون');
      final owner = find.text('معلومات المالك والأدمن — الحساب الأول');
      final cashier = find.text('معلومات الكاشير وإعداداته الافتراضية');
      expect(
        tester.getTopLeft(customer).dy,
        lessThan(tester.getTopLeft(owner).dy),
      );
      expect(
        tester.getTopLeft(owner).dy,
        lessThan(tester.getTopLeft(cashier).dy),
      );

      final name = tester.getTopLeft(find.text('اسم الزبون'));
      final phone = tester.getTopLeft(find.text('الهاتف'));
      if (width == 320) {
        expect(name.dx, phone.dx);
        expect(name.dy, lessThan(phone.dy));
      } else {
        expect(name.dx, isNot(phone.dx));
        expect(name.dy, phone.dy);
      }
      await tester.ensureVisible(find.text('تفعيل أونلاين'));
      await tester.pumpAndSettle();
      expect(find.text('تفعيل أونلاين').hitTestable(), findsOneWidget);
      expect(find.text('حفظ').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
