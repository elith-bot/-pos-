import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:starter_app/core/app_theme.dart';
import 'package:starter_app/models/user_model.dart';
import 'package:starter_app/screens/pos_screen.dart';
import 'package:starter_app/screens/main_navigation_screen.dart';
import 'package:starter_app/screens/analytics_screen.dart';
import 'package:starter_app/screens/expenses_screen.dart';
import 'package:starter_app/screens/settings_screen.dart';
import 'package:starter_app/services/api_service.dart';
import 'package:starter_app/services/system_settings_service.dart';
import 'package:starter_app/services/theme_service.dart';

const product = {
  'id': 1,
  'name': 'شوكولاتة جالاكسي سادة',
  'category': 'حلويات',
  'selling_price': 1500,
  'purchase_price': 1000,
  'unit_profit': 500,
  'stock_quantity': 100,
};

void main() {
  final savedOrders = <Map<String, dynamic>>[];
  var failSave = false;
  Map<String, dynamic>? snapshot;
  Map<String, dynamic>? startedGame;
  Map<String, dynamic>? gameSession;
  Map<String, dynamic>? assignedGame;
  Map<String, dynamic>? deviceTable;
  List<Map<String, dynamic>> finishedGameSessions = [];
  var notificationRead = false;
  http.Response response(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
  MockClient client() => MockClient((request) async {
    final path = request.url.path;
    if (path == '/api/sales/games/notifications') {
      return response({
        'notifications': [
          if (gameSession?['remaining_seconds'] == 0)
            {
              'id': 9, 'type': 'game_time_expired', 'station_name': 'بليارد 1',
              'station_id': 7, 'timestamp': 1000, 'read': notificationRead,
            },
        ],
      });
    }
    if (path == '/api/sales/games/notifications/9/read' &&
        request.method == 'POST') {
      notificationRead = true;
      return response({'status': 'success'});
    }
    if (path == '/api/sales/games/stations') {
      return response({
        'stations': [{
          'id': 7,
          'name': 'بليارد 1',
          'game': 'billiards',
          'hourly_rate': 6000,
          'session': gameSession,
          'table': deviceTable,
          'finished_sessions': finishedGameSessions,
        }],
      });
    }
    if (path == '/api/sales/games/stations/7/start') {
      startedGame = jsonDecode(request.body) as Map<String, dynamic>;
      if (startedGame?['duration_minutes'] case final int minutes) {
        gameSession = {
          'id': 9, 'name': 'بليارد 1', 'table_id': startedGame?['table_id'],
          'running': false, 'minutes': minutes, 'seconds': minutes * 60,
          'amount': minutes * 100, 'hourly_rate': 6000,
        };
      } else if (startedGame?['limit_minutes'] case final int minutes) {
        gameSession = {
          'id': 9, 'name': 'بليارد 1', 'table_id': startedGame?['table_id'],
          'running': true, 'minutes': 1, 'seconds': 0, 'amount': 100,
          'hourly_rate': 6000, 'remaining_seconds': minutes * 60,
        };
      }
      return response({'session': gameSession}, 201);
    }
    if (path == '/api/sales/games/sessions/9/stop') {
      gameSession!['running'] = false;
      gameSession!['seconds'] = 61;
      gameSession!['minutes'] = 2;
      gameSession!['amount'] = 200;
      return response({'session': gameSession});
    }
    if (path == '/api/sales/games/sessions/9/pause' ||
        path == '/api/sales/games/sessions/9/resume') {
      final paused = path.endsWith('/pause');
      gameSession!['paused'] = paused;
      gameSession!['running'] = !paused;
      return response({'session': gameSession});
    }
    if (path == '/api/sales/games/sessions/9/edit') {
      final minutes = (jsonDecode(request.body) as Map<String, dynamic>)['duration_minutes'] as int;
      gameSession!['minutes'] = minutes;
      gameSession!['amount'] = minutes * 100;
      return response({'session': gameSession});
    }
    if (path == '/api/sales/games/sessions/9/cancel') {
      gameSession = null;
      return response({'status': 'success'});
    }
    if (path == '/api/sales/games/sessions/9/assign-table') {
      assignedGame = jsonDecode(request.body) as Map<String, dynamic>;
      gameSession?['table_id'] = assignedGame!['table_id'];
      return response({'session': gameSession});
    }
    if (path.endsWith('/products'))
      return response({
        'products': [product],
      });
    if (path == '/api/inventory/materials') {
      return response({
        'materials': [{'id': 1, 'name': 'دقيق', 'unit': 'g'}],
      });
    }
    if (path.endsWith('/tables'))
      return response({
        'tables': [
          {
            'id': 1,
            'name': 'طاولة 1',
            'table_number': 1,
            'is_active': snapshot != null,
            'total_price': 1500,
          },
          {'id': 2, 'name': 'طاولة 2', 'table_number': 2, 'is_active': false},
          if (deviceTable case final table?) table,
        ],
      });
    if (path.endsWith('/order')) {
      if (request.method == 'POST') {
        final payload = jsonDecode(request.body) as Map<String, dynamic>;
        savedOrders.add(payload);
        if (failSave) return response({'error': 'تعذر الحفظ'}, 500);
        snapshot = payload;
        return response({'success': true});
      }
      return response({
        'has_order': snapshot != null,
        if (snapshot != null) 'order': {'cart_state': snapshot},
        'game_sessions': [
          if (gameSession?['table_id'] case final int tableId)
            if (path == '/api/tables/$tableId/order') gameSession,
        ],
      });
    }
    if (path.endsWith('/health'))
      return response({
        'server': 'online',
        'db_connected': true,
        'db_type': 'sqlite',
      });
    if (path.endsWith('/expenses'))
      return response({
        'expenses': [
          {
            'id': 1,
            'title': 'فاتورة الكهرباء',
            'amount': 1000,
            'category': 'خدمات',
            'created_by': 'المدير',
            'created_at': '2026-10-31 10:00:00',
          },
        ],
      });
    return response({});
  });

  testWidgets('mobile report sections and expandable settings stay reachable', (
    tester,
  ) async {
    await http.runWithClient(() async {
      for (final width in [320.0, 390.0]) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 850);
        for (final entry in [
          (
            const AnalyticsScreen(),
            ['الملخص', 'الرسوم والدفع', 'المنتجات والطلبات'],
          ),
          (const ExpensesScreen(), ['السجل', 'الملخص', 'التصنيفات']),
        ]) {
          await tester.pumpWidget(
            MaterialApp(theme: AppTheme.lightTheme, home: entry.$1),
          );
          await tester.pumpAndSettle();
          for (final label in entry.$2) {
            final chip = find.widgetWithText(ChoiceChip, label);
            await tester.ensureVisible(chip);
            await tester.pumpAndSettle();
            await tester.tap(chip);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull, reason: '$width $label');
          }
          await tester.pumpWidget(const SizedBox());
        }
        await tester.pumpWidget(
          MaterialApp(theme: AppTheme.lightTheme, home: const SettingsScreen()),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('حسابك'));
        await tester.pumpAndSettle();
        expect(find.text('تغيير كلمة المرور'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    }, client);
  });

  setUp(() {
    savedOrders.clear();
    snapshot = null;
    failSave = false;
    startedGame = null;
    gameSession = null;
    deviceTable = null;
    finishedGameSessions = [];
    notificationRead = false;
    assignedGame = null;
    ApiService.authToken = 'test';
    ApiService.currentUser = UserModel(
      id: 1,
      username: 'owner',
      fullName: 'المدير',
      role: 'owner',
      isActive: true,
      createdAt: '',
    );
    ThemeService.themeModeNotifier.value = ThemeMode.light;
  });

  Future<void> open(
    WidgetTester tester,
    double width, {
    bool dark = false,
    bool navigation = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 850);
    ThemeService.themeModeNotifier.value = dark
        ? ThemeMode.dark
        : ThemeMode.light;
    await tester.pumpWidget(
      MaterialApp(
        theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
        home: navigation ? const MainNavigationScreen() : const PosScreen(),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('tapping the product title adds to the cart once', (tester) async {
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
    await http.runWithClient(() async {
      await open(tester, 1800);
      await tester.tap(find.text('شوكولاتة جالاكسي سادة').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cart-1')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }, client);
  });

  testWidgets('games are under tables and can start against a table', (tester) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await http.runWithClient(() async {
      await open(tester, 390);
      await tester.tap(find.byKey(const ValueKey('pos-section-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('الألعاب'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('بدء الجلسة'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('بيع مباشر'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('طاولة 2').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('ابدأ'));
      await tester.pumpAndSettle();
      expect(startedGame, {'table_id': 2});
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }, client);
  });

  testWidgets('adding a finished game to a cart asks for the destination', (tester) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    gameSession = {
      'id': 9, 'name': 'بليارد 1', 'table_id': null,
      'running': false, 'minutes': 2, 'seconds': 82, 'amount': 200, 'hourly_rate': 6000,
    };
    await http.runWithClient(() async {
      await open(tester, 390);
      await tester.tap(find.byKey(const ValueKey('pos-section-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('الألعاب'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(OutlinedButton, 'إضافة لسلة البيع'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('طاولة 2').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'إضافة'));
      await tester.pumpAndSettle();
      expect(assignedGame, {'table_id': 2});
      expect(find.text('200 د.ع'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }, client);
  });

  testWidgets('finished sessions are grouped in their device card', (tester) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    finishedGameSessions = [
      {'id': 9, 'name': 'بليارد 1', 'table_id': 1, 'minutes': 60, 'amount': 6000},
      {'id': 10, 'name': 'بليارد 1', 'table_id': 2, 'minutes': 30, 'amount': 3000},
    ];
    await http.runWithClient(() async {
      await open(tester, 390);
      await tester.tap(find.byKey(const ValueKey('pos-section-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('الألعاب'));
      await tester.pumpAndSettle();
      final card = find.ancestor(
        of: find.text('بليارد 1'),
        matching: find.byType(Card),
      );
      expect(card, findsOneWidget);
      final section = find.descendant(
        of: card,
        matching: find.text('الجلسات المنتهية (2)'),
      );
      expect(section, findsOneWidget);
      for (final label in ['المجموع 9000 د.ع', '60 دقيقة', '30 دقيقة', 'تُحسب على طاولة 2']) {
        expect(find.descendant(of: card, matching: find.text(label)), findsOneWidget);
      }
      await tester.tap(section);
      await tester.pumpAndSettle();
      expect(find.text('60 دقيقة'), findsNothing);
      expect(find.text('المجموع 9000 د.ع'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }, client);
  });

  testWidgets('device account opens the products and starts its own session', (
    tester,
  ) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    deviceTable = {
      'id': 7,
      'name': 'بليارد 1',
      'table_number': -7,
      'game_station_id': 7,
      'is_active': false,
    };
    await http.runWithClient(() async {
      await open(tester, 390);
      await tester.tap(find.byKey(const ValueKey('pos-section-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('table-7')), findsNothing);
      await tester.tap(find.text('الألعاب'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('فتح حساب الجهاز'));
      await tester.pumpAndSettle();
      expect(find.text('طلب بليارد 1'), findsWidgets);
      expect(find.text(product['name'] as String), findsWidgets);
      await tester.tap(find.text('إضافة لعب'));
      await tester.pumpAndSettle();
      expect(find.text('ألعاب • بليارد 1'), findsOneWidget);
      await tester.tap(find.text('بدء الجلسة'));
      await tester.pumpAndSettle();
      expect(startedGame, {'table_id': 7});
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }, client);
  });

  testWidgets('expired game alerts count as unread and open the right device', (
    tester,
  ) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await http.runWithClient(() async {
      await open(tester, 390, navigation: true);
      await tester.tap(find.text('إضافة لعب'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('بدء عدّاد بمدة'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ساعة واحدة'));
      await tester.tap(find.text('متابعة'));
      await tester.pumpAndSettle();
      expect(startedGame, {'table_id': null, 'limit_minutes': 60});
      expect(find.textContaining('الوقت المتبقي'), findsOneWidget);
      await tester.tap(find.byTooltip('إغلاق'));
      await tester.pumpAndSettle();
      gameSession!['remaining_seconds'] = 0;
      gameSession!['seconds'] = 3600;
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.byTooltip('الإشعارات • 1 غير مقروءة'), findsOneWidget);
      await tester.tap(find.byTooltip('الإشعارات • 1 غير مقروءة'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('انتهى وقت اللعب'));
      await tester.pumpAndSettle();
      expect(notificationRead, isTrue);
      expect(find.text('ألعاب • بليارد 1'), findsOneWidget);
      expect(find.text('إنهاء الوقت'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byTooltip('الإشعارات'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }, client);
  });

  testWidgets('recorded duration appears in the open table cart', (tester) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await http.runWithClient(() async {
      await open(tester, 390);
      await tester.tap(find.byKey(const ValueKey('pos-section-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('table-1')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'opening the table');
      await tester.tap(find.text('إضافة لعب'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'opening the game picker');
      expect(find.text('إضافة جهاز'), findsOneWidget);
      await tester.tap(find.text('تسجيل مدة لعب'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'opening the duration form');
      await tester.enterText(find.widgetWithText(TextFormField, 'الساعات'), '١');
      await tester.enterText(find.widgetWithText(TextFormField, 'الدقائق'), '٣٠');
      await tester.tap(find.text('إضافة للحساب'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'recording the duration');
      expect(startedGame, {'table_id': 1, 'duration_minutes': 90});
      await tester.tap(find.byTooltip('إغلاق'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pos-section-2')));
      await tester.pumpAndSettle();
      expect(find.text('90 دقيقة • 9000 د.ع'), findsOneWidget);
      expect(find.text('إكمال الطلب • 9000 د.ع'), findsOneWidget);
      await tester.tap(find.byTooltip('خيارات جلسة اللعب'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('تعديل مدة اللعب'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ساعة واحدة'));
      await tester.tap(find.text('حفظ التعديل'));
      await tester.pumpAndSettle();
      expect(find.text('60 دقيقة • 6000 د.ع'), findsOneWidget);
      await tester.tap(find.byTooltip('خيارات جلسة اللعب'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('إزالة الجلسة من السلة'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('إلغاء الجلسة'));
      await tester.pumpAndSettle();
      expect(find.text('60 دقيقة • 6000 د.ع'), findsNothing);
      expect(gameSession, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }, client);
  });

  testWidgets('direct game panel adds a stopped session to the sale cart', (tester) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    gameSession = {
      'id': 9, 'name': 'بليارد 1', 'table_id': null, 'running': true,
      'minutes': 1, 'seconds': 15, 'amount': 100, 'hourly_rate': 6000,
    };
    await http.runWithClient(() async {
      await open(tester, 390);
      await tester.tap(find.text('إضافة لعب'));
      await tester.pumpAndSettle();
      expect(find.text('ألعاب • بيع مباشر'), findsOneWidget);
      expect(find.text('إضافة جهاز'), findsOneWidget);
      await tester.tap(find.text('إيقاف مؤقت'));
      await tester.pumpAndSettle();
      expect(find.text('متوقفة مؤقتاً'), findsOneWidget);
      await tester.tap(find.text('استئناف الجلسة'));
      await tester.pumpAndSettle();
      expect(find.text('قيد اللعب'), findsOneWidget);
      await tester.tap(find.text('إنهاء الوقت'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('إغلاق'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pos-section-2')));
      await tester.pumpAndSettle();
      expect(find.text('إكمال الطلب • 200 د.ع'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }, client);
  });

  testWidgets('table game panel shows busy devices without changing another table session', (tester) async {
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    gameSession = {
      'id': 9, 'name': 'بليارد 1', 'table_id': 2, 'running': true,
      'minutes': 1, 'seconds': 15, 'amount': 100, 'hourly_rate': 6000,
    };
    await http.runWithClient(() async {
      await open(tester, 390);
      await tester.tap(find.byKey(const ValueKey('pos-section-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('table-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('إضافة لعب'));
      await tester.pumpAndSettle();
      expect(find.text('بليارد 1'), findsOneWidget);
      expect(find.text('تُحسب على طاولة 2'), findsOneWidget);
      expect(find.text('بدء الجلسة'), findsNothing);
      expect(find.text('إنهاء الوقت'), findsNothing);
      expect(find.text('إضافة جهاز'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }, client);
  });

  testWidgets('product quantity mode and measurement switches show relevant fields', (
    tester,
  ) async {
    final settings = SystemSettingsService.values;
    SystemSettingsService.values = {'tabs': {'inventory': true}};
    addTearDown(() {
      SystemSettingsService.values = settings;
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
    await http.runWithClient(() async {
      await open(tester, 1440);
      await tester.tap(find.byTooltip('إضافة منتج'));
      await tester.pumpAndSettle();
      expect(find.text('الكمية الأولية'), findsOneWidget);
      expect(find.text('يباع بالوزن؟'), findsNothing);

      Future<void> selectMode(String label) async {
        final picker = find.byKey(const ValueKey('product-quantity-mode'));
        await tester.ensureVisible(picker);
        await tester.tap(picker);
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      await selectMode('وزن');
      expect(find.text('الوزن الأولي (غم)'), findsOneWidget);
      expect(find.text('خطوة الوزن (+/-)'), findsOneWidget);
      await selectMode('حسب المواد الأولية');
      expect(find.text('المواد الأولية والوصفة'), findsOneWidget);
      expect(find.text('إضافة مادة للوصفة'), findsOneWidget);
      expect(find.widgetWithText(SwitchListTile, 'يحتاج تحضير بالمطبخ'), findsOneWidget);
      expect(find.text('إعدادات التحضير بالمطبخ'), findsNothing);
      expect(find.text('الوزن الأولي (غم)'), findsNothing);
      expect(find.text('الكمية الأولية'), findsNothing);

      await selectMode('كمية عددية');
      Future<void> toggle(String label) async {
        final tile = find.widgetWithText(SwitchListTile, label);
        await tester.ensureVisible(tile);
        await tester.tap(tile);
        await tester.pumpAndSettle();
      }

      await toggle('إضافة قياسات / ألوان / طعم / أنواع متعددة');
      await toggle('كمية مخزن مشتركة بين كل القياسات؟');
      expect(find.text('الكمية الأولية'), findsNothing);
      expect(find.text('سعر البيع'), findsOneWidget);
      await toggle('سعر شراء وبيع مشترك بين كل القياسات؟');
      expect(find.text('سعر الشراء'), findsNothing);
      expect(find.text('سعر البيع'), findsNothing);
      expect(tester.takeException(), isNull);
    }, client);
  });

  testWidgets('sending two kitchen orders clears the cart after each send', (
    tester,
  ) async {
    final settings = SystemSettingsService.values;
    SystemSettingsService.values = {
      'tabs': {'inventory': true}, 'kitchen_enabled': true,
    };
    addTearDown(() {
      SystemSettingsService.values = settings;
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
    final sent = <String>{};
    await http.runWithClient(() async {
      await open(tester, 1800);
      for (var count = 1; count <= 2; count++) {
        await tester.tap(find.byKey(const ValueKey('add-product-1')));
        await tester.pumpAndSettle();
        final send = find.text('إرسال للمطبخ');
        await tester.tap(send);
        await tester.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        await tester.tap(find.descendant(of: dialog, matching: find.text('إرسال')));
        await tester.pumpAndSettle();
        expect(sent.length, count);
        expect(find.byKey(const ValueKey('cart-1')), findsNothing);
      }
      await tester.tap(find.byKey(const ValueKey('pos-section-3')));
      await tester.pumpAndSettle();
      expect(find.text('طلبات المطبخ (2)'), findsOneWidget);
      expect(find.byKey(const ValueKey('kitchen-order-2')), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }, () => MockClient((request) async {
      switch (request.url.path) {
        case '/api/products':
          return response({'products': [{...product, 'needs_prep': true}]});
        case '/api/kitchen/draft':
          return response({'draft': null, 'sent': []});
        case '/api/kitchen/send':
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          sent.add(body['request_id'] as String);
          return response({'id': sent.length, 'added': 1, 'parked': true});
        case '/api/kitchen/checkout-queue':
          return response({
            'orders': [
              for (var id = 1; id <= sent.length; id++)
                {
                  'id': id, 'state': 'queued', 'label': 'سفري', 'parked': true,
                  'lines': [], 'extras': [], 'total': 1500,
                },
            ],
          });
        default:
          return response({});
      }
    }));
  });

  testWidgets('Windows cart keeps its physical width and moves into a tab', (
    tester,
  ) async {
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
    await http.runWithClient(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await open(tester, 1920);
        tester.view.physicalSize = const Size(2880, 1720);
        final cart = find.byKey(const ValueKey('pos-cart-panel'));
        final checkout = find.byKey(const ValueKey('checkout'));
        double? checkoutHeight;
        for (final ratio in [1.0, 1.5, 2.0]) {
          tester.view.devicePixelRatio = ratio;
          await tester.pumpAndSettle();
          expect(tester.getSize(cart).width * ratio, closeTo(585, .01));
          final top = tester.getTopLeft(checkout);
          final bottom = tester.getBottomLeft(checkout);
          final height = (bottom.dy - top.dy) * ratio;
          checkoutHeight ??= height;
          expect(height, closeTo(checkoutHeight, .1));
          expect(find.byKey(const ValueKey('pos-section-2')), findsNothing);
        }
        await tester.tap(find.byKey(const ValueKey('add-product-1')));
        tester.view.physicalSize = const Size(1600, 1500);
        await tester.pumpAndSettle();
        expect(cart.hitTestable(), findsNothing);
        await tester.tap(find.byKey(const ValueKey('pos-section-2')));
        await tester.pumpAndSettle();
        expect(tester.getSize(cart).width * 2, closeTo(585, .01));
        expect(find.byKey(const ValueKey('cart-1')).hitTestable(), findsOneWidget);
        expect(checkout.hitTestable(), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }, client);
  });

  testWidgets('restock opens the sticker preview for the same variant and quantity', (
    tester,
  ) async {
    var restockSucceeds = false;
    var previewRequests = 0;
    await http.runWithClient(() async {
      await open(tester, 1400);

      Future<void> restock() async {
        await tester.tap(find.byTooltip('إدارة المنتج'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('توريد المخزون'));
        await tester.pumpAndSettle();
        await tester.tap(find.descendant(
          of: find.byType(SimpleDialog), matching: find.text('XL'),
        ));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'الكمية المضافة للمخزن'),
          '17',
        );
        await tester.tap(find.text('تأكيد التوريد والأسعار'));
        await tester.pumpAndSettle();
      }

      await restock();
      expect(previewRequests, 0);
      restockSucceeds = true;
      await restock();
      expect(previewRequests, 1);
      final copies = find.widgetWithText(TextField, 'عدد الستيكرات');
      expect(tester.widget<TextField>(copies).controller!.text, '17');
    }, () => MockClient((request) async {
      switch (request.url.path) {
        case '/api/products':
          return response({
            'products': [
              {
                ...product,
                'has_variants': true,
                'variants': [
                  {'id': 2, 'name': 'XL'},
                  {'id': 3, 'name': 'M'},
                ],
              },
            ],
          });
        case '/api/products/1/restock':
          final payload = jsonDecode(request.body) as Map<String, dynamic>;
          expect(payload['variant_id'], 2);
          expect(payload['added_quantity'], 17);
          return response({}, restockSucceeds ? 200 : 400);
        case '/api/products/1/sticker-preview':
          previewRequests++;
          expect(request.url.queryParameters['variant_id'], '2');
          return response({'status': 'success', 'barcode': '1234'});
        default:
          return response({});
      }
    }));
  });

  testWidgets('new product measurements default to shared stock and prices', (
    tester,
  ) async {
    await http.runWithClient(() async {
      await open(tester, 1400);
      await tester.tap(find.byTooltip('إضافة منتج'));
      await tester.pumpAndSettle();
      final measurements = find.text('إضافة قياسات / ألوان / طعم / أنواع متعددة');
      await tester.ensureVisible(measurements);
      await tester.tap(measurements);
      await tester.pumpAndSettle();
      for (final label in [
        'كمية مخزن مشتركة بين كل القياسات؟',
        'سعر شراء وبيع مشترك بين كل القياسات؟',
      ]) {
        final setting = find.widgetWithText(SwitchListTile, label);
        expect(tester.widget<SwitchListTile>(setting).value, isTrue);
      }
    }, client);
  });

  testWidgets(
    'products, tables and cart fit phone, tablet and desktop in both themes',
    (tester) async {
      await http.runWithClient(() async {
        for (final dark in [false, true]) {
          for (final width in [320.0, 390.0, 768.0, 1400.0]) {
            await open(tester, width, dark: dark);
            expect(tester.takeException(), isNull);
            await tester.tap(find.byKey(const ValueKey('add-product-1')));
            await tester.pumpAndSettle();
            if (width < 1100) {
              await tester.tap(find.byKey(const ValueKey('pos-section-2')));
              await tester.pumpAndSettle();
            }
            expect(find.byKey(const ValueKey('cart-1')), findsOneWidget);
            expect(tester.takeException(), isNull);
            await tester.tap(find.byKey(const ValueKey('pos-section-1')));
            await tester.pumpAndSettle();
            expect(find.byKey(const ValueKey('table-1')), findsOneWidget);
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox());
          }
        }
      }, client);
    },
  );

  testWidgets(
    'phone tabs keep quantities; saved table clears on exit and restores on reopen',
    (tester) async {
      await http.runWithClient(() async {
        await open(tester, 390);
        await tester.tap(find.byKey(const ValueKey('pos-section-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('table-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('add-product-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('pos-section-2')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('cart-1')), findsOneWidget);
        await tester.tap(find.text('حفظ ورجوع'));
        await tester.pumpAndSettle();
        expect(savedOrders.last['items'][0]['quantity'], 1);
        await tester.tap(find.byKey(const ValueKey('pos-section-2')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('cart-1')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('pos-section-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('table-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('pos-section-2')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('cart-1')), findsOneWidget);
        failSave = true;
        await tester.tap(find.text('حفظ ورجوع'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('cart-1')), findsOneWidget);
        expect(find.text('حفظ ورجوع'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }, client);
    },
  );

  testWidgets(
    'mobile app navigation preserves the direct-sale cart and expanded totals can scroll with keyboard',
    (tester) async {
      await http.runWithClient(() async {
        await open(tester, 390, navigation: true);
        expect(find.byType(NavigationBar), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('add-product-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('الإعدادات').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('المبيعات').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('pos-section-2')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('cart-1')), findsOneWidget);
        final summary = find.byType(CartSummaryWidget);
        await tester.ensureVisible(summary);
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.descendant(of: summary, matching: find.text('عرض التفاصيل')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(of: summary, matching: find.text('عرض التفاصيل')),
        );
        await tester.pumpAndSettle();
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('مجموع صافي الربح:'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        tester.view.resetViewInsets();
        await tester.pumpWidget(const SizedBox());
      }, client);
    },
  );
}
