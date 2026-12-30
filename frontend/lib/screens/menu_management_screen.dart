import 'dart:convert';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/api_service.dart';
import '../services/permissions_service.dart';

class MenuManagementScreen extends StatefulWidget {
  const MenuManagementScreen({super.key});
  @override
  State<MenuManagementScreen> createState() => _MenuManagementScreenState();
}

class _MenuManagementScreenState extends State<MenuManagementScreen> {
  Map<String, dynamic>? settings;
  List<dynamic> orders = [];
  final origin = TextEditingController();
  final hidden = <int>{};
  bool enabled = true, games = false, busy = false;
  String? error;
  Timer? timer;
  bool get manage => appPermissions.has('menu.manage');
  bool get review => appPermissions.has('menu.orders');

  @override
  void initState() {
    super.initState();
    _load();
    if (review) {
      timer = Timer.periodic(const Duration(seconds: 10), (_) async {
        if (busy) return;
        try {
          final result = await ApiService.businessRequest('/api/menu/orders');
          if (mounted && !busy) setState(() => orders = result['orders'] as List);
        } catch (_) {}
      });
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    origin.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (mounted) setState(() { busy = true; error = null; });
    try {
      final config = manage ? await ApiService.businessRequest('/api/menu/manage') : null;
      final queue = review ? await ApiService.businessRequest('/api/menu/orders') : null;
      if (!mounted) return;
      setState(() {
        if (config != null) {
          settings = config;
          enabled = config['enabled'] == true;
          games = config['games'] == true;
          hidden..clear()..addAll(List<int>.from(config['hidden_products']));
          origin.text = config['public_origin'] as String? ?? '';
        }
        if (queue != null) orders = queue['orders'] as List;
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _save() async {
    setState(() => busy = true);
    try {
      await ApiService.businessRequest('/api/menu/manage', method: 'PUT', body: {
        'enabled': enabled, 'games': games, 'hidden_products': hidden.toList(),
        'public_origin': origin.text.trim(),
      });
      await _load();
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); busy = false; });
    }
  }

  Future<void> _decide(int id, String action) async {
    setState(() => busy = true);
    try {
      await ApiService.businessRequest('/api/menu/orders', method: 'POST',
          body: {'id': id, 'action': action});
      await _load();
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); busy = false; });
    }
  }

  Future<void> _copy(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تم نسخ الرابط')),
    );
  }

  void _qr(Map<String, dynamic> link) {
    showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: Text(link['name'] as String),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Image.memory(base64Decode(link['qr'] as String), width: 240, height: 240,
            filterQuality: FilterQuality.none),
        SelectableText(link['url'] as String, textDirection: TextDirection.ltr),
      ]),
      actions: [
        TextButton(onPressed: () => _copy(link['url'] as String), child: const Text('نسخ الرابط')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('إغلاق')),
      ],
    ));
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: ListView(padding: const EdgeInsets.all(16), children: [
      Row(children: [
        const Expanded(child: Text('المنيو الإلكتروني', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold))),
        IconButton(onPressed: busy ? null : _load, tooltip: 'تحديث', icon: const Icon(Icons.refresh)),
      ]),
      if (busy) const LinearProgressIndicator(),
      if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
      if (review) ...[
        const ListTile(title: Text('طلبات الزبائن بانتظار المراجعة')),
        if (orders.isEmpty) const Text('ماكو طلبات جديدة حالياً.'),
        for (final order in orders)
          Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('طلب #${order['id']} • ${order['table_name']}', style: Theme.of(context).textTheme.titleLarge),
              for (final item in order['items'] as List)
                Text('${item['name']} × ${item['quantity']} — ${item['total']} د.ع'),
              for (final game in order['games'] as List)
                Text('${game['name']} • ${game['minutes']} دقيقة'),
              Wrap(spacing: 8, children: [
                FilledButton(onPressed: busy ? null : () => _decide(order['id'] as int, 'accept'),
                    child: const Text('قبول وإضافة للحساب')),
                TextButton(onPressed: busy ? null : () => _decide(order['id'] as int, 'reject'),
                    child: const Text('رفض')),
              ]),
            ],
          ))),
      ],
      if (manage && settings != null) ...[
        const Divider(),
        SwitchListTile(title: const Text('تفعيل المنيو'), value: enabled,
            onChanged: busy ? null : (v) => setState(() => enabled = v)),
        SwitchListTile(title: const Text('إظهار الألعاب في المنيو'), value: games,
            onChanged: busy ? null : (v) => setState(() => games = v)),
        TextField(controller: origin, textDirection: TextDirection.ltr,
          decoration: const InputDecoration(labelText: 'رابط الموقع الأساسي',
            hintText: 'https://example.com', helperText: 'اتركه فارغاً لاستخدام عنوان السيرفر الحالي')),
        const SizedBox(height: 12),
        FilledButton(onPressed: busy ? null : _save, child: const Text('حفظ إعدادات المنيو')),
        ListTile(title: const Text('الرابط العام'), subtitle: SelectableText(settings!['url'] as String),
          trailing: IconButton(onPressed: () => _copy(settings!['url'] as String), icon: const Icon(Icons.copy))),
        const Text('روابط الطاولات والأجهزة', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
        for (final link in settings!['links'] as List)
          ListTile(title: Text(link['name'] as String), subtitle: SelectableText(link['url'] as String),
            trailing: IconButton(onPressed: () => _qr(Map<String, dynamic>.from(link)),
                tooltip: 'عرض رمز QR', icon: const Icon(Icons.qr_code))),
        const Divider(),
        const Text('الأصناف الظاهرة في المنيو', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
        for (final product in settings!['products'] as List)
          CheckboxListTile(title: Text(product['name'] as String), value: !hidden.contains(product['id']),
            onChanged: busy ? null : (v) => setState(() {
              final id = product['id'] as int;
              if (v == true) { hidden.remove(id); } else { hidden.add(id); }
            })),
      ],
    ]),
  );
}
