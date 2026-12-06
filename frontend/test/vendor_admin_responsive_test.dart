import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starter_app/admin_main.dart';

void main() {
  testWidgets(
    'customer form keeps values until owner validation and save succeed',
    (tester) async {
      final submissions = <Map<String, dynamic>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                child: const Text('فتح الاستمارة'),
                onPressed: () => showDialog<Map<String, dynamic>>(
                  context: context,
                  builder: (_) => CustomerForm(
                    onlineAvailable: false,
                    onSave: (data) async {
                      submissions.add(data);
                      if (submissions.length == 1)
                        throw const FormatException('رفض تجريبي من الخادم');
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('فتح الاستمارة'));
      await tester.pumpAndSettle();

      Future<void> enter(String label, String value) async {
        final field = find.widgetWithText(TextFormField, label);
        await tester.ensureVisible(field);
        await tester.enterText(field, value);
        await tester.pumpAndSettle();
      }

      await enter('اسم الزبون', 'Example customer');
      await enter('اسم النشاط', 'Example shop');
      await enter('اسم المالك', 'Example owner');
      await enter('هاتف المالك لتسجيل الدخول', '١٢٣abc');
      await enter('كلمة مرور المالك', '1234567');
      await tester.tap(find.text('حفظ'));
      await tester.pumpAndSettle();
      expect(find.text('أدخل من 7 إلى 20 رقماً'), findsOneWidget);
      expect(find.text('أدخل 8 أحرف على الأقل'), findsOneWidget);
      expect(submissions, isEmpty);

      await enter('هاتف المالك لتسجيل الدخول', '+٩٦٤ (۷۷۰) ١٢٣-٤٥٦٧');
      await enter('كلمة مرور المالك', 'example passphrase');
      await tester.tap(find.text('حفظ'));
      await tester.pumpAndSettle();
      expect(find.text('رفض تجريبي من الخادم'), findsOneWidget);
      expect(submissions.single['customer_name'], 'Example customer');

      await tester.tap(find.text('حفظ'));
      await tester.pumpAndSettle();
      expect(find.byType(CustomerForm), findsNothing);
      expect(submissions.last, submissions.first);
    },
  );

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
          home: Scaffold(
            body: CustomerForm(
              onlineAvailable: true,
              activity: {
                'presets': [
                  {
                    'id': 'supermarket',
                    'label': 'سوبر ماركت',
                    'tabs': {'sales': true, 'tables': false},
                  },
                  {
                    'id': 'restaurant',
                    'label': 'مطعم أو مقهى',
                    'tabs': {'sales': true, 'tables': true},
                  },
                ],
                'tabs': [
                  {'id': 'sales', 'label': 'المبيعات'},
                  {'id': 'tables', 'label': 'الطاولات'},
                ],
                'roles': [
                  {'id': 'cashier', 'name': 'كاشير', 'permissions': <String>[]},
                ],
                'role_groups': [
                  {
                    'label': 'المنتجات',
                    'permissions': {'products.view': 'عرض المنتجات'},
                  },
                ],
              },
            ),
          ),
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
      final hours = find.text('مدة تسجيل الدخول (بالساعات)');
      await tester.ensureVisible(hours);
      expect(find.text('24'), findsOneWidget);
      final activity = find.text('سوبر ماركت');
      await tester.ensureVisible(activity);
      await tester.tap(activity);
      await tester.pumpAndSettle();
      await tester.tap(find.text('مطعم أو مقهى').last);
      await tester.pumpAndSettle();
      final tables = find.widgetWithText(FilterChip, 'الطاولات');
      expect(tester.widget<FilterChip>(tables).selected, isTrue);
      final sales = find.widgetWithText(FilterChip, 'المبيعات');
      await tester.ensureVisible(sales);
      await tester.tap(sales);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(tables).selected, isFalse);

      await tester.ensureVisible(find.text('تفعيل أونلاين'));
      await tester.pumpAndSettle();
      expect(find.text('تفعيل أونلاين').hitTestable(), findsOneWidget);
      expect(find.text('حفظ').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
