import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/app_theme.dart';
import '../services/api_service.dart';
import '../services/permissions_service.dart';
import '../services/system_settings_service.dart';
import '../widgets/branding_editor.dart';
import '../widgets/moon_pos_brand.dart';

class MenuManagementScreen extends StatefulWidget {
  const MenuManagementScreen({super.key});
  @override
  State<MenuManagementScreen> createState() => _MenuManagementScreenState();
}

class _MenuManagementScreenState extends State<MenuManagementScreen> {
  Map<String, dynamic>? config;
  List<dynamic> orders = [];
  final origin = TextEditingController();
  final hidden = <int>{};
  bool enabled = true, games = false, busy = false;
  String? error;
  String section = 'orders';
  Timer? timer;
  bool get manage => appPermissions.has('menu.manage');
  bool get review => appPermissions.has('menu.orders');
  bool get canViewOrderPrices =>
      appPermissions.has('sales.create') ||
      appPermissions.has('sales.view_all');
  bool get dirty {
    final c = config;
    if (c == null) return false;
    return enabled != c['enabled'] ||
        games != c['games'] ||
        origin.text.trim() != (c['public_origin'] ?? '');
  }

  @override
  void initState() {
    super.initState();
    if (!review) section = 'links';
    _load();
    if (review)
      timer = Timer.periodic(const Duration(seconds: 10), (_) {
        if (!busy) _refreshOrders();
      });
  }

  @override
  void dispose() {
    timer?.cancel();
    origin.dispose();
    super.dispose();
  }

  Future<void> _refreshOrders() async {
    if (!review) return;
    try {
      final result = await ApiService.businessRequest('/api/menu/orders');
      if (mounted) setState(() => orders = result['orders'] as List);
    } catch (_) {}
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final data = manage
          ? await ApiService.businessRequest('/api/menu/manage')
          : null;
      if (!mounted) return;
      setState(() {
        if (data != null) {
          config = data;
          enabled = data['enabled'] == true;
          games = data['games'] == true;
          hidden
            ..clear()
            ..addAll(List<int>.from(data['hidden_products'] as List));
          origin.text = data['public_origin'] as String? ?? '';
        }
      });
      await _refreshOrders();
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _save() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final latest = await ApiService.businessRequest('/api/menu/manage');
      await ApiService.businessRequest(
        '/api/menu/manage',
        method: 'PUT',
        body: {
          'enabled': enabled,
          'games': games,
          'hidden_products': latest['hidden_products'],
          'public_origin': origin.text.trim(),
        },
      );
      await _load();
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('تم حفظ إعدادات المنيو')));
    } catch (e) {
      if (mounted)
        setState(() {
          error = e.toString();
          busy = false;
        });
    }
  }

  Future<void> _decide(int id, String action) async {
    if (action == 'reject') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('رفض الطلب #$id؟'),
          content: const Text('لن يُضاف الطلب إلى حساب الطاولة.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('رجوع'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('رفض الطلب'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await ApiService.businessRequest(
        '/api/menu/orders',
        method: 'POST',
        body: {'id': id, 'action': action},
      );
      await _refreshOrders();
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _refresh() async {
    if (dirty) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('تجاهل التغييرات؟'),
          content: const Text('تحديث البيانات يلغي التغييرات غير المحفوظة.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('رجوع'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('تحديث'),
            ),
          ],
        ),
      );
      if (discard != true || !mounted) return;
    }
    await _load();
  }

  Future<void> _copy(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (mounted)
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('تم نسخ الرابط')));
  }

  void _qr(Map<String, dynamic> link) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${link['name']} · QR ${link['table_number']}'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.memory(
              base64Decode(link['qr'] as String),
              width: 230,
              height: 230,
              filterQuality: FilterQuality.none,
            ),
            const SizedBox(height: 12),
            SelectableText(
              link['url'] as String,
              textDirection: TextDirection.ltr,
            ),
          ],
        ),
        actions: [
          FilledButton.tonalIcon(
            onPressed: () async {
              try {
                final number = link['table_number'];
                final saved = await ApiService.savePngExport(
                  base64Decode(link['qr'] as String),
                  'pos-qr-table-$number.png',
                );
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      'تم حفظ QR الطاولة $number كصورة في ${saved['folder']}',
                    ),
                  ),
                );
              } catch (error) {
                if (ctx.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('تعذر حفظ صورة QR: $error')),
                  );
                }
              }
            },
            icon: const Icon(Icons.download_outlined),
            label: const Text('تصدير كصورة'),
          ),
          TextButton.icon(
            onPressed: () => _copy(link['url'] as String),
            icon: const Icon(Icons.copy),
            label: const Text('نسخ الرابط'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  Widget _surface(
    Widget child, {
    EdgeInsets padding = const EdgeInsets.all(16),
    Color? hue,
  }) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: AppColors.cardTint(hue ?? AppColors.cardHues[0]),
      border: Border.all(
        color: AppColors.cardBorder(hue ?? AppColors.cardHues[0]),
      ),
      borderRadius: BorderRadius.circular(20),
    ),
    child: child,
  );

  Widget _metric(String title, String value, IconData icon, Color color) =>
      _surface(
        Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: color.withOpacity(.14),
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(icon, color: color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.bodySmall),
                  Text(
                    value,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        hue: color,
      );

  Widget _header() {
    final headerInk = AppColors.onButton;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [AppColors.secondary, AppColors.primarySolid],
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.secondary.withOpacity(.2),
            blurRadius: 22,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Stack(
        children: [
          PositionedDirectional(
            end: -32,
            top: -55,
            child: Container(
              width: 170,
              height: 170,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: AppColors.accent.withOpacity(.24),
                  width: 2,
                ),
              ),
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 10,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        MoonPosBrand(size: 34, foregroundColor: headerInk),
                        Container(width: 1, height: 34, color: Colors.white38),
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(.15),
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color: AppColors.accent.withOpacity(.65),
                            ),
                          ),
                          alignment: Alignment.center,
                          child: const BusinessLogo(size: 28),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              SystemSettingsService.businessName,
                              style: TextStyle(
                                color: headerInk,
                                fontWeight: FontWeight.bold,
                                fontSize: 18,
                              ),
                            ),
                            Text(
                              'إدارة المنيو الإلكتروني',
                              style: TextStyle(
                                color: headerInk.withOpacity(.72),
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'تحديث البيانات',
                    onPressed: busy ? null : _refresh,
                    icon: Icon(Icons.refresh, color: headerInk),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'تابع طلبات الزبائن وأدر الأصناف وروابط الطاولات من مكان واحد.',
                style: TextStyle(
                  color: headerInk.withOpacity(.72),
                  height: 1.5,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _orderQuantity(dynamic item) {
    final quantity = item['quantity'];
    if (quantity is! num) return '$quantity';
    final formatted = quantity == quantity.roundToDouble()
        ? quantity.toStringAsFixed(0)
        : quantity.toString();
    if (item['is_weight'] == true) return '$formatted غم';
    return formatted;
  }

  String _orderTime(dynamic value) {
    if (value is! String || value.isEmpty) return 'الوقت غير مسجل';
    final parsed = DateTime.tryParse(value);
    if (parsed == null) return 'الوقت غير مسجل';
    final local = parsed.toLocal();
    final date =
        '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
    final time =
        '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
    return '$date • $time';
  }

  String _orderMoney(dynamic value) {
    if (value is! num) return '—';
    return '${value.toStringAsFixed(value == value.roundToDouble() ? 0 : 2)} د.ع';
  }

  Widget _orderCard(dynamic order) {
    final items = order['items'] as List;
    final gameItems = order['games'] as List;
    final tableNumber = order['table_number'];
    final tableName = order['table_name'] as String? ?? '';
    final total = canViewOrderPrices
        ? items.fold<num>(
                0,
                (sum, item) => sum + ((item['total'] as num?) ?? 0),
              ) +
              gameItems.fold<num>(
                0,
                (sum, item) => sum + ((item['total'] as num?) ?? 0),
              )
        : 0;
    return _surface(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.receipt_long_outlined),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'طلب #${order['id']}',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _detailChip(
                Icons.table_restaurant_outlined,
                tableNumber == null
                    ? tableName
                    : 'طاولة $tableNumber • $tableName',
              ),
              _detailChip(
                Icons.schedule_outlined,
                _orderTime(order['created_at']),
              ),
              _detailChip(Icons.pending_actions_outlined, 'بانتظار المراجعة'),
            ],
          ),
          const Divider(height: 24),
          for (final item in items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          '${item['name'] ?? 'منتج'} × ${_orderQuantity(item)}',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (canViewOrderPrices)
                        Text(
                          _orderMoney(item['total']),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                    ],
                  ),
                  if (canViewOrderPrices && item['unit_selling_price'] is num)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        'سعر الوحدة${item['is_weight'] == true ? ' لكل ${item['weight_unit_grams'] ?? 1000} غم' : ''}: '
                        '${_orderMoney(item['unit_selling_price'])}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                ],
              ),
            ),
          for (final game in gameItems)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text('${game['name']} • ${game['minutes']} دقيقة'),
                  ),
                  if (canViewOrderPrices) Text(_orderMoney(game['total'])),
                ],
              ),
            ),
          const Divider(height: 24),
          if (canViewOrderPrices)
            Text(
              'الإجمالي  ${_orderMoney(total)}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: busy
                    ? null
                    : () => _decide(order['id'] as int, 'accept'),
                icon: const Icon(Icons.check),
                label: const Text('قبول وإضافة للحساب'),
              ),
              OutlinedButton(
                onPressed: busy
                    ? null
                    : () => _decide(order['id'] as int, 'reject'),
                child: const Text('رفض'),
              ),
            ],
          ),
        ],
      ),
      hue: AppColors.cardHues[(order['id'] as int) % AppColors.cardHues.length],
    );
  }

  Widget _detailChip(IconData icon, String label) => Chip(
    avatar: Icon(icon, size: 17),
    label: Text(label),
    visualDensity: VisualDensity.compact,
    padding: EdgeInsets.zero,
  );

  Widget _links() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _surface(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'الرابط العام',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            SelectableText(
              config!['url'] as String,
              textDirection: TextDirection.ltr,
            ),
            TextButton.icon(
              onPressed: () => _copy(config!['url'] as String),
              icon: const Icon(Icons.copy),
              label: const Text('نسخ الرابط'),
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      for (final link in config!['links'] as List)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _surface(
            Row(
              children: [
                const Icon(Icons.qr_code_2, size: 32),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        link['name'] as String,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      SelectableText(
                        link['url'] as String,
                        textDirection: TextDirection.ltr,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'نسخ الرابط',
                  onPressed: () => _copy(link['url'] as String),
                  icon: const Icon(Icons.copy),
                ),
                IconButton(
                  tooltip: 'عرض QR',
                  onPressed: () => _qr(Map<String, dynamic>.from(link)),
                  icon: const Icon(Icons.qr_code),
                ),
              ],
            ),
          ),
        ),
    ],
  );

  Widget _settings() => _surface(
    Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          title: const Text('تفعيل المنيو'),
          subtitle: const Text('السماح بعرض القائمة للزبائن'),
          value: enabled,
          onChanged: busy ? null : (v) => setState(() => enabled = v),
        ),
        SwitchListTile(
          title: const Text('إظهار الألعاب'),
          subtitle: const Text('يتطلب تفعيل الألعاب من إعدادات النظام'),
          value: games,
          onChanged: busy ? null : (v) => setState(() => games = v),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: origin,
          textDirection: TextDirection.ltr,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            labelText: 'رابط الموقع الأساسي',
            hintText: 'https://example.com',
            helperText: 'فارغ لاستخدام عنوان السيرفر الحالي',
            border: OutlineInputBorder(),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final sections = <(String, String, IconData)>[
      if (review) ('orders', 'الطلبات', Icons.receipt_long_outlined),
      if (manage) ...[
        ('links', 'الروابط وQR', Icons.qr_code_2),
        ('settings', 'الإعدادات', Icons.tune),
      ],
    ];
    return Directionality(
      textDirection: TextDirection.rtl,
      child: LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 850;
          return Column(
            children: [
              if (busy) const LinearProgressIndicator(minHeight: 2),
              Expanded(
                child: ListView(
                  padding: EdgeInsets.all(wide ? 24 : 12),
                  children: [
                    _header(),
                    const SizedBox(height: 16),
                    if (manage && config != null)
                      LayoutBuilder(
                        builder: (context, area) {
                          final width = area.maxWidth >= 720
                              ? (area.maxWidth - 24) / 3
                              : area.maxWidth;
                          return Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            children: [
                              if (review)
                                SizedBox(
                                  width: width,
                                  child: _metric(
                                    'طلبات بانتظار المراجعة',
                                    '${orders.length}',
                                    Icons.pending_actions,
                                    const Color(0xffb98035),
                                  ),
                                ),
                              SizedBox(
                                width: width,
                                child: _metric(
                                  'الأصناف الظاهرة',
                                  '${(config!['products'] as List).length - hidden.length}',
                                  Icons.restaurant_menu,
                                  const Color(0xff168276),
                                ),
                              ),
                              SizedBox(
                                width: width,
                                child: _metric(
                                  'حالة المنيو',
                                  enabled ? 'مفعّل' : 'متوقف',
                                  Icons.storefront_outlined,
                                  const Color(0xff4388be),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    const SizedBox(height: 18),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final s in sections)
                            Padding(
                              padding: const EdgeInsets.only(left: 8),
                              child: ChoiceChip(
                                avatar: Icon(s.$3, size: 18),
                                label: Text(s.$2),
                                selected: section == s.$1,
                                onSelected: (_) =>
                                    setState(() => section = s.$1),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (error != null)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    if (section == 'orders' && review) ...[
                      Text(
                        'طلبات بانتظار المراجعة',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 12),
                      if (orders.isEmpty)
                        _surface(
                          const Center(
                            child: Padding(
                              padding: EdgeInsets.all(24),
                              child: Text('ماكو طلبات جديدة حالياً.'),
                            ),
                          ),
                        ),
                      for (final order in orders)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _orderCard(order),
                        ),
                    ],
                    if (manage && config != null) ...[
                      if (section == 'links') _links(),
                      if (section == 'settings') _settings(),
                    ],
                  ],
                ),
              ),
              if (dirty)
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        const Expanded(child: Text('تغييرات غير محفوظة')),
                        TextButton(
                          onPressed: busy ? null : _refresh,
                          child: const Text('تجاهل'),
                        ),
                        FilledButton.icon(
                          onPressed: busy ? null : _save,
                          icon: const Icon(Icons.save_outlined),
                          label: const Text('حفظ'),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
