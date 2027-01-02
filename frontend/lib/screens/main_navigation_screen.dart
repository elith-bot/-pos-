import 'dart:async';

import 'package:flutter/material.dart';
import '../core/app_theme.dart';
import '../services/api_service.dart';
import '../services/session_service.dart';
import '../services/permissions_service.dart';
import '../services/theme_service.dart';
import 'pos_screen.dart';
import 'expenses_screen.dart';
import 'analytics_screen.dart';
import 'employees_screen.dart';
import 'settings_screen.dart';
import 'auth_screen.dart';
import 'hr_screen.dart';
import 'exports_screen.dart';
import 'activation_screen.dart';
import 'support_screen.dart';
import 'inventory_kitchen_screen.dart';
import 'notifications_screen.dart';
import 'timed_games_screen.dart';
import 'menu_management_screen.dart';
import '../services/system_settings_service.dart';
import '../widgets/branding_editor.dart';
import '../widgets/moon_pos_brand.dart';

class MainNavigationScreen extends StatefulWidget {
  const MainNavigationScreen({super.key});
  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen> {
  final _posKey = GlobalKey<PosScreenState>();
  final Set<int> _visited = {};
  int _selected = 0;
  bool _navigating = false;
  final _notifications = ValueNotifier<(List<PosNotification>, String?)>((
    [],
    null,
  ));
  Future<void>? _notificationRefresh;
  Timer? _notificationTimer;
  bool _notificationsInitialized = false;
  late final List<(String, IconData, Widget)> _pages;
  String _landingPage = 'none';
  @override
  void initState() {
    super.initState();
    // Session validation/login supplies the current persisted role settings.
    final descriptors = ApiService.currentUser?.availableRoles.isNotEmpty == true
        ? ApiService.currentUser!.availableRoles
        : ApiService.roleCatalog;
    _landingPage =
        '${descriptors.where((r) => r['id'] == ApiService.currentUser?.role).firstOrNull?['default_page'] ?? _roleLandingFallback()}';
    _pages = [
      if (appPermissions.has('products.view') ||
          appPermissions.has('tables.view'))
        (
          'المبيعات والطاولات',
          Icons.point_of_sale,
          PosScreen(key: _posKey, startOnTables: _landingPage == 'tables'),
        ),
      if (appPermissions.has('inventory.view') ||
          appPermissions.has('kitchen.view'))
        (
          'المخزن والمطبخ',
          Icons.inventory_2_outlined,
          const InventoryKitchenScreen(),
        ),
      if (appPermissions.canManageExpenses)
        (
          'المصاريف',
          Icons.account_balance_wallet_outlined,
          const ExpensesScreen(),
        ),
      if (appPermissions.canViewGeneralStats)
        ('الإحصائيات', Icons.bar_chart, const AnalyticsScreen()),
      if (appPermissions.canManageEmployees)
        ('الموظفون', Icons.badge_outlined, const EmployeesScreen()),
      if (appPermissions.has('menu.manage') ||
          appPermissions.has('menu.orders'))
        (
          'المنيو الإلكتروني',
          Icons.menu_book_outlined,
          const MenuManagementScreen(),
        ),
      if (appPermissions.canManageSettings)
        ('الإعدادات', Icons.settings_outlined, const SettingsScreen()),
    ];
    final landingIndex = _pages.indexWhere(
      (page) =>
          _tabKey(page.$3) == _landingPage ||
          (_landingPage == 'tables' && page.$3 is PosScreen),
    );
    _selected = landingIndex >= 0 ? landingIndex : 0;
    if (_pages.isNotEmpty) _visited.add(_selected);
    ThemeService.themeModeNotifier.addListener(_themeChanged);
    ApiService.onSessionExpired = _expired;
    ApiService.onLicenseRequired = _licenseRequired;
    SystemSettingsService.revision.addListener(_settingsChanged);
    SystemSettingsService.refresh().catchError((_) {});
    if (appPermissions.has('sales.create') ||
        appPermissions.has('menu.orders')) {
      unawaited(_refreshNotifications());
      _notificationTimer = Timer.periodic(
        const Duration(seconds: 5),
        (_) => unawaited(_refreshNotifications()),
      );
    }
  }

  String _roleLandingFallback() => switch (ApiService.currentUser?.role) {
    'owner' || 'developer' => 'analytics',
    _ => 'sales',
  };

  String _tabKey(Widget page) => page is PosScreen
      ? 'sales'
      : page is InventoryKitchenScreen
      ? 'inventory'
      : page is ExpensesScreen
      ? 'expenses'
      : page is AnalyticsScreen
      ? 'analytics'
      : page is EmployeesScreen
      ? 'employees'
      : page is MenuManagementScreen
      ? 'menu'
      : 'settings';
  List<int> get _visible => [
    for (var i = 0; i < _pages.length; i++)
      if (SystemSettingsService.visible(_tabKey(_pages[i].$3)) &&
          (_pages[i].$3 is! InventoryKitchenScreen ||
              appPermissions.has('inventory.view') ||
              SystemSettingsService.kitchenEnabled))
        i,
  ];
  void _settingsChanged() {
    if (!mounted) return;
    setState(() {
      if (!_visible.contains(_selected)) {
        if (_pages.isNotEmpty) {
          _selected = _pages.length - 1;
          _visited.add(_selected);
        }
      }
    });
  }

  void _licenseRequired() {
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const ActivationScreen()),
      (_) => false,
    );
  }

  void _themeChanged() {
    if (mounted) setState(() {});
  }

  void _expired() async {
    await SessionService.clearSession();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('انتهت الجلسة أو تغيرت صلاحياتك. سجل الدخول مجدداً.'),
      ),
    );
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const AuthScreen()),
      (_) => false,
    );
  }

  @override
  void dispose() {
    _notificationTimer?.cancel();
    _notifications.dispose();
    ThemeService.themeModeNotifier.removeListener(_themeChanged);
    ApiService.onSessionExpired = null;
    ApiService.onLicenseRequired = null;
    SystemSettingsService.revision.removeListener(_settingsChanged);
    super.dispose();
  }

  Future<void> _refreshNotifications() =>
      _notificationRefresh ??= _loadNotifications().whenComplete(() {
        _notificationRefresh = null;
      });

  Future<void> _loadNotifications() async {
    try {
      final previousMenuIds = _notifications.value.$1
          .where((item) => item.type == 'menu_order')
          .map((item) => item.id)
          .toSet();
      final next = <PosNotification>[];
      if (appPermissions.has('sales.create')) {
        final games = await ApiService.businessRequest(
          '/api/sales/games/notifications',
        );
        next.addAll([
          for (final item in games['notifications'] as List)
            PosNotification.fromJson(item as Map<String, dynamic>),
        ]);
      }
      if (appPermissions.has('menu.orders')) {
        final menu = await ApiService.businessRequest(
          '/api/menu/notifications',
        );
        next.addAll([
          for (final item in menu['notifications'] as List)
            PosNotification.fromJson(item as Map<String, dynamic>),
        ]);
      }
      next.sort((a, b) => b.occurredAt.compareTo(a.occurredAt));
      if (!mounted) return;
      _notifications.value = (next, null);
      if (_notificationsInitialized) {
        final newOrders = next.where(
          (item) =>
              item.type == 'menu_order' &&
              !item.read &&
              !previousMenuIds.contains(item.id),
        );
        final newest = newOrders.firstOrNull;
        if (newest != null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('وصل طلب من المنيو • ${newest.tableName}'),
              action: SnackBarAction(
                label: 'عرض',
                onPressed: () {
                  final menuIndex = _pages.indexWhere(
                    (page) => page.$3 is MenuManagementScreen,
                  );
                  if (menuIndex >= 0) unawaited(_select(menuIndex));
                },
              ),
            ),
          );
        }
      }
      _notificationsInitialized = true;
    } catch (_) {
      if (mounted) {
        _notifications.value = (
          _notifications.value.$1,
          'تعذر تحديث الإشعارات',
        );
      }
    }
  }

  Future<void> _showNotifications() async {
    unawaited(_refreshNotifications());
    final notification = await Navigator.push<PosNotification>(
      context,
      MaterialPageRoute(
        builder: (_) => NotificationsScreen(
          feed: _notifications,
          onRefresh: _refreshNotifications,
        ),
      ),
    );
    if (!mounted || notification == null) return;
    if (!notification.read) {
      try {
        final readPath = notification.type == 'menu_order'
            ? '/api/menu/notifications/${notification.id}/read'
            : '/api/sales/games/notifications/${notification.id}/read';
        await ApiService.businessRequest(readPath, method: 'POST');
        await _notificationRefresh;
        if (mounted) unawaited(_refreshNotifications());
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('تعذر تعليم الإشعار كمقروء')),
          );
        }
      }
    }
    if (!mounted) return;
    if (notification.type == 'menu_order') {
      final menuIndex = _pages.indexWhere(
        (page) => page.$3 is MenuManagementScreen,
      );
      if (menuIndex >= 0) await _select(menuIndex);
      return;
    }
    if (notification.type != 'game_time_expired') return;
    final tables = await ApiService.getTables();
    if (!mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            appBar: AppBar(title: Text('ألعاب • ${notification.stationName}')),
            body: TimedGamesScreen(
              tables: tables,
              stationId: notification.stationId,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _select(int index) async {
    if (_navigating || index == _selected) return;
    _navigating = true;
    final saved = await _posKey.currentState?.prepareToLeave() ?? true;
    _navigating = false;
    if (!mounted || !saved) return;
    setState(() {
      _selected = index;
      _visited.add(index);
    });
    if (_pages[index].$3 is PosScreen)
      await _posKey.currentState?.refreshWorkStock();
  }

  Future<void> _logout() async {
    if (_navigating) return;
    if (!(await _posKey.currentState?.prepareToLeave() ?? true) || !mounted)
      return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تسجيل الخروج؟'),
        content: const Text(
          'طلبات الطاولات والطلبات المرسلة للمطبخ محفوظة. سلة البيع المباشر غير المرسلة ستُترك عند تسجيل الخروج.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تسجيل الخروج'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ApiService.logout();
    await SessionService.clearSession();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const AuthScreen()),
      (_) => false,
    );
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 700;
        final visible = _visible;
        return Scaffold(
          appBar: AppBar(
            title: Row(
              children: [
                MoonPosBrand(size: compact ? 28 : 36),
                const SizedBox(width: 8),
                Container(
                  height: compact ? 30 : 38,
                  width: 1,
                  color: AppColors.border.withValues(alpha: .35),
                ),
                const SizedBox(width: 8),
                BusinessLogo(size: compact ? 26 : 34),
                const SizedBox(width: 7),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        SystemSettingsService.businessName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: compact ? 13 : 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        '${ApiService.currentUser?.fullName ?? ''} • ${ApiService.currentUser?.roleArabic ?? ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: compact ? 9 : 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              if (appPermissions.canManageSettings)
                IconButton(
                  tooltip: 'الدعم الفني والصيانة',
                  icon: const Icon(Icons.headset_mic_outlined),
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SupportScreen()),
                  ),
                ),
              if (_pages.isNotEmpty &&
                  (appPermissions.has('exports.cart') ||
                      appPermissions.has('exports.orders') ||
                      appPermissions.has('exports.reports')))
                IconButton(
                  tooltip: 'الملفات المصدّرة',
                  icon: const Icon(Icons.folder_open_outlined),
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const ExportsScreen()),
                  ),
                ),
              if (_pages.isNotEmpty)
                IconButton(
                  tooltip: 'عقدي وشروط العمل',
                  icon: const Icon(Icons.description_outlined),
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const MyContractScreen()),
                  ),
                ),
              IconButton(
                tooltip: 'تبديل المظهر',
                onPressed: ThemeService.toggleTheme,
                icon: Icon(
                  ThemeService.isDark
                      ? Icons.light_mode
                      : Icons.dark_mode_outlined,
                ),
              ),
              IconButton(
                tooltip: 'تسجيل الخروج',
                onPressed: _logout,
                icon: const Icon(Icons.logout),
              ),
              if (appPermissions.has('sales.create') ||
                  appPermissions.has('menu.orders'))
                ValueListenableBuilder(
                  valueListenable: _notifications,
                  builder: (context, feed, _) {
                    final count = feed.$1.where((item) => !item.read).length;
                    return IconButton(
                      tooltip: count == 0
                          ? 'الإشعارات'
                          : 'الإشعارات • $count غير مقروءة',
                      onPressed: _showNotifications,
                      icon: Badge.count(
                        count: count,
                        isLabelVisible: count > 0,
                        child: const Icon(Icons.notifications_outlined),
                      ),
                    );
                  },
                ),
            ],
            bottom: compact
                ? null
                : PreferredSize(
                    preferredSize: const Size.fromHeight(58),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final i in visible)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 8,
                              ),
                              child: TextButton.icon(
                                style: TextButton.styleFrom(
                                  backgroundColor: i == _selected
                                      ? AppColors.primaryLight.withValues(
                                          alpha: .12,
                                        )
                                      : Colors.transparent,
                                ),
                                onPressed: () => _select(i),
                                icon: Icon(_pages[i].$2),
                                label: Text(_pages[i].$1),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
          ),
          bottomNavigationBar: compact && visible.length > 1
              ? NavigationBar(
                  selectedIndex: visible.indexOf(_selected),
                  onDestinationSelected: (index) => _select(visible[index]),
                  height: 68,
                  backgroundColor: AppColors.surface,
                  indicatorColor: AppColors.primaryLight.withValues(alpha: .12),
                  labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
                  destinations: [
                    for (final i in visible)
                      NavigationDestination(
                        icon: Icon(_pages[i].$2),
                        label: _pages[i].$3 is PosScreen
                            ? 'المبيعات'
                            : _pages[i].$1,
                      ),
                  ],
                )
              : null,
          body: _pages.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(28),
                    child: Text(
                      'لا توجد واجهة متاحة لهذا الدور. اطلب من المالك تفعيل صلاحية عرض مناسبة لهذا الدور.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : IndexedStack(
                  index: _selected,
                  children: [
                    for (var i = 0; i < _pages.length; i++)
                      TickerMode(
                        enabled: i == _selected,
                        child: _visited.contains(i)
                            ? (_pages[i].$3 is AnalyticsScreen
                                  ? AnalyticsScreen(isActive: i == _selected)
                                  : _pages[i].$3)
                            : const SizedBox.shrink(),
                      ),
                  ],
                ),
        );
      },
    ),
  );
}
