import 'package:flutter/material.dart';
import '../services/api_service.dart';

class MenuVisibilityTile extends StatefulWidget {
  const MenuVisibilityTile({super.key, required this.productId});
  final int productId;

  @override
  State<MenuVisibilityTile> createState() => _MenuVisibilityTileState();
}

class _MenuVisibilityTileState extends State<MenuVisibilityTile> {
  bool? visible;
  bool saving = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final data = await ApiService.businessRequest('/api/menu/manage');
      final hidden = List<int>.from(data['hidden_products'] as List);
      if (mounted) setState(() => visible = !hidden.contains(widget.productId));
    } catch (_) {
      // The menu settings may be unavailable for this account or connection.
    }
  }

  Future<void> change(bool value) async {
    setState(() {
      saving = true;
      visible = value;
    });
    try {
      final data = await ApiService.businessRequest('/api/menu/manage');
      final hidden = Set<int>.from(data['hidden_products'] as List);
      if (value) {
        hidden.remove(widget.productId);
      } else {
        hidden.add(widget.productId);
      }
      await ApiService.businessRequest(
        '/api/menu/manage',
        method: 'PUT',
        body: {
          'enabled': data['enabled'],
          'games': data['games'],
          'public_origin': data['public_origin'] ?? '',
          'hidden_products': hidden.toList(),
        },
      );
    } catch (_) {
      if (mounted) {
        setState(() => visible = !value);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر حفظ ظهور المنتج في المنيو')),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (visible == null) return const SizedBox.shrink();
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('إظهار في المنيو الإلكتروني'),
      subtitle: const Text('يُحفظ خيار الظهور مباشرة عند تغييره'),
      value: visible!,
      onChanged: saving ? null : change,
    );
  }
}
