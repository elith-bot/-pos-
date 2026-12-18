import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:starter_app/models/user_model.dart';
import 'package:starter_app/screens/main_navigation_screen.dart';
import 'package:starter_app/services/api_service.dart';
import 'package:starter_app/services/pending_checkout.dart';
import 'package:starter_app/widgets/product_masonry.dart';
import 'package:starter_app/widgets/sale_receipt_dialog.dart';
import 'package:starter_app/services/local_store_native.dart'
    if (dart.library.html) 'package:starter_app/services/local_store_web.dart'
    as preferences;

void main() {
  testWidgets(
    'receipt automatic printing can be turned on and off for future sales',
    (tester) async {
      ApiService.authToken = 'receipt-test';
      ApiService.currentUser = UserModel(
        id: 19,
        username: 'receipt-widget-${DateTime.now().microsecondsSinceEpoch}',
        fullName: 'كاشير',
        role: 'cashier',
        isActive: true,
        createdAt: '',
      );
      final key = 'receipt-printing:${ApiService.checkoutScope}';
      addTearDown(() {
        preferences.store.remove(key);
        ApiService.authToken = null;
        ApiService.currentUser = null;
      });
      final printed = <Map<String, dynamic>>[];
      Future<void> open(int id, {required bool checkout}) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          MaterialApp(
            home: SaleReceiptDialog(sale: {'id': id}, afterCheckout: checkout),
          ),
        );
        await tester.pumpAndSettle();
      }

      await http.runWithClient(
        () async {
          await open(1, checkout: true);
          expect(printed, isEmpty);
          await tester.tap(find.text('80 ملم'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('58 ملم').last);
          await tester.pumpAndSettle();
          await tester.tap(find.byType(Switch));
          await tester.pumpAndSettle();
          await open(1, checkout: false);
          expect(printed, isEmpty);
          await open(2, checkout: true);
          expect(printed.single['paper_mm'], 58);
          await tester.tap(find.byType(Switch));
          await tester.pumpAndSettle();
          await open(3, checkout: true);
          expect(printed, hasLength(1));
        },
        () => MockClient((request) async {
          if (request.method == 'POST')
            printed.add(Map<String, dynamic>.from(jsonDecode(request.body)));
          return http.Response(
            jsonEncode({
              'printers': ['Thermal'],
              'default_printer': 'Thermal',
            }),
            200,
          );
        }),
      );
    },
  );

  testWidgets(
    'pending checkout survives reopening and retries the original sale',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 1000);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      ApiService.authToken = 'pending-test';
      ApiService.currentUser = UserModel(
        id: 17,
        username: 'pending-widget-${DateTime.now().microsecondsSinceEpoch}',
        fullName: 'كاشير تجريبي',
        role: 'admin',
        isActive: true,
        createdAt: '',
      );
      final scope = ApiService.checkoutScope!;
      addTearDown(() {
        PendingCheckout.firstFor(scope)?.remove();
        ApiService.authToken = null;
        ApiService.currentUser = null;
      });
      final submissions = <String>[];
      var connected = false;
      http.Response reply(Object body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

      await http.runWithClient(
        () async {
          const app = MaterialApp(home: MainNavigationScreen());
          await tester.pumpWidget(app);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('add-product-1')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('checkout')));
          await tester.pumpAndSettle();
          expect(find.text('بيع بانتظار التأكيد'), findsOneWidget);
          expect(submissions, hasLength(1));
          expect(PendingCheckout.firstFor(scope)?.key, isNotNull);

          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
          await tester.pumpWidget(app);
          await tester.pumpAndSettle();
          expect(find.text('بيع بانتظار التأكيد'), findsOneWidget);
          expect(submissions, hasLength(2));
          connected = true;
          await tester.pump(const Duration(seconds: 10));
          await tester.pumpAndSettle();
          expect(submissions, hasLength(3));
          expect(submissions.toSet(), hasLength(1));
          expect(PendingCheckout.firstFor(scope), isNull);
          expect(find.text('بيع بانتظار التأكيد'), findsNothing);
          await tester.pumpWidget(const SizedBox());
        },
        () => MockClient((request) async {
          switch (request.url.path) {
            case '/api/products':
              return reply({
                'products': [
                  {
                    'id': 1,
                    'name': 'منتج اختبار',
                    'selling_price': 1500,
                    'stock_quantity': 10,
                  },
                ],
              });
            case '/api/tables':
              return reply({'tables': []});
            case '/api/sales/checkout-target':
              return reply({'target': 'pending-test-authority'});
            case '/api/sales':
              expect(
                PendingCheckout.firstFor(scope)?.body,
                jsonDecode(request.body),
              );
              submissions.add(request.body);
              if (!connected) return reply({'message': 'تعذر الاتصال'}, 503);
              return reply({
                'status': 'success',
                'sale': {'id': 1},
              });
            default:
              return reply({});
          }
        }),
      );
    },
  );

  testWidgets(
    'cards fill the shortest column and reflow after height changes',
    (tester) async {
      Future<void> layout(double firstHeight, int columns) async {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.rtl,
            child: SingleChildScrollView(
              child: ProductMasonry(
                columns: columns,
                children: [
                  for (var i = 0; i < 6; i++)
                    SizedBox(
                      key: ValueKey('card-$i'),
                      height: i == 0 ? firstHeight : 100,
                    ),
                ],
              ),
            ),
          ),
        );
      }

      await layout(300, 3);
      final first = tester.getRect(find.byKey(const ValueKey('card-0')));
      final short = tester.getRect(find.byKey(const ValueKey('card-1')));
      final next = tester.getRect(find.byKey(const ValueKey('card-3')));
      expect(first.left, greaterThan(short.left));
      expect(next.left, short.left);
      expect(next.top, short.bottom + 12);
      expect(next.top, lessThan(first.bottom));
      // A failed/removed image changes height without leaving a hole.
      await layout(100, 3);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('card-3'))).dx,
        first.left,
      );
      await layout(100, 1);
      for (var i = 1; i < 6; i++) {
        expect(tester.getTopLeft(find.byKey(ValueKey('card-$i'))).dy, i * 112);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'report refreshes after checkout and on return, preserving period',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 1000);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      ApiService.authToken = 'checkout-widget-test';
      addTearDown(() {
        ApiService.authToken = null;
        ApiService.currentUser = null;
      });
      ApiService.currentUser = UserModel(
        id: 1,
        username: 'checkout-widget-${DateTime.now().microsecondsSinceEpoch}',
        fullName: 'مدير',
        role: 'admin',
        isActive: true,
        createdAt: '',
      );
      var sales = 0;
      var receiptPrints = 0;
      var reports = 0;
      var period = '';
      http.Response reply(Object body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: MainNavigationScreen()),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(TextButton, 'الإحصائيات'));
          await tester.pumpAndSettle();
          expect(reports, 1);
          await tester.tap(find.widgetWithText(ChoiceChip, 'كل الفترات'));
          await tester.pumpAndSettle();
          expect(period, 'all');
          await tester.tap(
            find.widgetWithText(TextButton, 'المبيعات والطاولات'),
          );
          await tester.pumpAndSettle();
          final before = reports;
          await tester.pump(const Duration(seconds: 31));
          expect(reports, before, reason: 'Hidden reports must not poll');
          await tester.tap(find.byKey(const ValueKey('add-product-1')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('checkout')));
          await tester.pumpAndSettle();
          expect(sales, 1);
          expect(find.text('معاينة وصل البيع'), findsOneWidget);
          expect(receiptPrints, 0);
          await tester.tap(find.text('طباعة الوصل'));
          await tester.pumpAndSettle();
          expect(receiptPrints, 1);
          expect(find.text('تم إرسال الوصل إلى الطابعة.'), findsOneWidget);
          await tester.tap(find.text('إغلاق'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(TextButton, 'الإحصائيات'));
          await tester.pumpAndSettle();
          expect(reports, before + 1);
          expect(period, 'all');
          expect(find.text('1543 د.ع'), findsWidgets);
          final activeCount = reports;
          await tester.pump(const Duration(seconds: 31));
          await tester.pumpAndSettle();
          expect(reports, activeCount + 1);
          // Expenses affect net profit and must trigger a visible report refresh.
          await ApiService.addExpense('نقل', 100, 'عام', '');
          await tester.pumpAndSettle();
          expect(reports, activeCount + 2);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        },
        () => MockClient((request) async {
          switch (request.url.path) {
            case '/api/products':
              return reply({
                'products': [
                  {
                    'id': 1,
                    'name': 'منتج تجريبي',
                    'selling_price': 1543,
                    'purchase_price': 1000,
                    'stock_quantity': 10,
                  },
                ],
              });
            case '/api/tables':
              return reply({'tables': []});
            case '/api/sales/checkout-target':
              return reply({'target': 'test-checkout-target'});
            case '/api/sales/receipt-printers':
              return reply({
                'printers': ['Thermal'],
                'default_printer': 'Thermal',
              });
            case '/api/sales/1/print-receipt':
              receiptPrints++;
              expect(jsonDecode(request.body)['printer_name'], 'Thermal');
              return reply({'status': 'success'});
            case '/api/sales':
              sales++;
              return reply({
                'status': 'success',
                'sale': {'id': sales},
              }, 201);
            case '/api/expenses':
              return reply({'status': 'success'}, 201);
            case '/api/stats':
              reports++;
              period = request.url.queryParameters['period']!;
              return reply({
                'stats': {
                  'total_sales_count': sales,
                  'total_revenue': sales * 1543,
                },
                'sales': [],
                'top_products': [],
                'payment_methods': {},
                'timeline': [],
              });
            default:
              return reply({});
          }
        }),
      );
    },
  );
}
