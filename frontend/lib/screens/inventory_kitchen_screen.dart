import 'dart:async';

import 'package:flutter/material.dart';
import '../core/app_theme.dart';

import '../services/api_service.dart';
import '../services/permissions_service.dart';
import '../services/system_settings_service.dart';
import '../models/product_model.dart';

const materialUnits = {
  'g': 'غرام',
  'kg': 'كيلوغرام',
  'ml': 'مل',
  'l': 'لتر',
  'piece': 'قطعة',
};
const prepStates = {
  'queued': 'جديد',
  'preparing': 'قيد التحضير',
  'ready': 'جاهز',
  'cancelled': 'ملغى',
};
const stockActions = {
  'supply': 'توريد',
  'reserve': 'حجز',
  'release': 'فك الحجز',
  'start': 'بدء التحضير',
  'consume': 'استهلاك عند البيع',
  'waste': 'هدر',
};

class InventoryKitchenScreen extends StatefulWidget {
  const InventoryKitchenScreen({super.key});

  @override
  State<InventoryKitchenScreen> createState() => _InventoryKitchenScreenState();
}

class _InventoryKitchenScreenState extends State<InventoryKitchenScreen> {
  Color _tint(int index) => AppColors.cardTint(AppColors.cardHues[index % AppColors.cardHues.length]);
  ShapeBorder _cardShape(int index) => RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(16),
    side: BorderSide(color: AppColors.cardBorder(AppColors.cardHues[index % AppColors.cardHues.length])),
  );
  List<dynamic> materials = [];
  List<dynamic> orders = [];
  List<ProductModel> products = [];
  bool showKitchen = false;
  bool showProducts = false;
  bool loading = false;
  bool changing = false;
  String? error;
  Timer? timer;

  bool get canInventory => appPermissions.has('inventory.view');
  bool get canKitchen =>
      SystemSettingsService.kitchenEnabled &&
      appPermissions.has('kitchen.view');
  bool get inKitchen => canKitchen && (showKitchen || !canInventory);

  @override
  void initState() {
    super.initState();
    unawaited(load());
    timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (inKitchen && !changing) unawaited(load(silent: true));
    });
    SystemSettingsService.revision.addListener(settingsChanged);
  }

  void settingsChanged() {
    if (mounted) setState(() {});
    unawaited(load());
  }

  @override
  void dispose() {
    timer?.cancel();
    SystemSettingsService.revision.removeListener(settingsChanged);
    super.dispose();
  }

  Future<void> load({bool silent = false}) async {
    if (loading || !mounted || (!canInventory && !canKitchen)) return;
    final kitchen = inKitchen;
    final productList = !kitchen && showProducts;
    loading = true;
    if (!silent) setState(() => error = null);
    try {
      final data = await ApiService.businessRequest(
        kitchen
            ? '/api/kitchen/orders'
            : productList
            ? '/api/products'
            : '/api/inventory/materials',
      );
      if (!mounted) return;
      setState(() {
        if (kitchen) {
          orders = data['orders'] as List;
        } else if (productList) {
          products = (data['products'] as List)
              .map((row) => ProductModel.fromJson(row as Map<String, dynamic>))
              .toList();
        } else {
          materials = data['materials'] as List;
        }
        error = null;
      });
    } catch (e) {
      if (mounted && !silent) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => loading = false);
      if (mounted &&
          (kitchen != inKitchen || productList != (!inKitchen && showProducts)))
        unawaited(load());
    }
  }

  Future<void> mutate(String path, Map<String, dynamic> body) async {
    if (changing) return;
    setState(() {
      changing = true;
      error = null;
    });
    try {
      await ApiService.businessRequest(path, method: 'POST', body: body);
      await load();
    } catch (e) {
      if (mounted) setState(() => error = '$e');
      rethrow;
    } finally {
      if (mounted) setState(() => changing = false);
    }
  }

  Future<void> materialDialog([Map<String, dynamic>? material]) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _MaterialDialog(
        material: material,
        save: (body) => mutate(
          material == null
              ? '/api/inventory/materials'
              : '/api/inventory/materials/${material['id']}/supply',
          body,
        ),
      ),
    );
  }

  Future<void> showReceipts() async {
    final data = await ApiService.businessRequest('/api/inventory/receipts');
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('توريد المواد'),
        scrollable: true,
        content: SizedBox(
          width: 460,
          child: Column(
            children: [
              if ((data['receipts'] as List).isEmpty)
                const Text('ماكو توريد مواد بعد.'),
              for (final receipt in data['receipts'])
                ListTile(
                  title: Text(
                    '${receipt['name']} • ${receipt['quantity']} ${materialUnits[receipt['unit']]}',
                  ),
                  subtitle: Text(
                    '${receipt['created_at']}  ${receipt['note']}',
                  ),
                  trailing: Text('${receipt['total_cost']} د.ع'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  Future<void> showMovements(Map<String, dynamic> material) async {
    try {
      final data = await ApiService.businessRequest(
        '/api/inventory/materials/${material['id']}/movements',
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('حركة ${material['name']}'),
          scrollable: true,
          content: SizedBox(
            width: 440,
            child: Column(
              children: [
                if ((data['movements'] as List).isEmpty)
                  const Text('ماكو حركات مسجلة.'),
                for (final row in data['movements'])
                  ListTile(
                    title: Text(
                      '${stockActions[row['action']]} • ${row['quantity']} ${materialUnits[material['unit']]}',
                    ),
                    subtitle: Text('${row['actor']} • ${row['created_at']}'),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  Future<void> transition(Map<String, dynamic> line, String state) async {
    if (state == 'cancelled') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('إلغاء ${line['title']}'),
          content: Text(
            line['state'] == 'queued'
                ? 'ترجع المواد المحجوزة للمتاح.'
                : 'تُسجّل المواد المستخدمة كهدر.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('رجوع'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('إلغاء الصنف'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    try {
      await mutate('/api/kitchen/lines/${line['id']}', {'state': state});
    } catch (_) {
      // The page displays API errors and keeps the order visible.
    }
  }

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 1050),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'المخزن والمطبخ',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (canInventory)
                ChoiceChip(
                  label: const Text('المخزن'),
                  selected: !inKitchen,
                  onSelected: (_) {
                    setState(() => showKitchen = false);
                    unawaited(load());
                  },
                ),
              if (canKitchen)
                ChoiceChip(
                  label: const Text('المطبخ'),
                  selected: inKitchen,
                  onSelected: (_) {
                    setState(() => showKitchen = true);
                    unawaited(load());
                  },
                ),
              OutlinedButton.icon(
                onPressed: () => load(),
                icon: const Icon(Icons.refresh),
                label: const Text('تحديث'),
              ),
              if (!inKitchen &&
                  !showProducts &&
                  appPermissions.has('inventory.manage'))
                FilledButton.icon(
                  onPressed: changing ? null : () => materialDialog(),
                  icon: const Icon(Icons.add),
                  label: const Text('مادة أولية'),
                ),
              if (!inKitchen &&
                  !showProducts &&
                  appPermissions.has('inventory.supply'))
                TextButton(
                  onPressed: () async {
                    try {
                      await showReceipts();
                    } catch (e) {
                      if (mounted) setState(() => error = '$e');
                    }
                  },
                  child: const Text('سجل التوريد'),
                ),
            ],
          ),
          if (loading || changing) const LinearProgressIndicator(),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          const SizedBox(height: 12),
          if (!inKitchen && canInventory)
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('المواد الأولية'),
                  selected: !showProducts,
                  onSelected: (_) {
                    setState(() => showProducts = false);
                    unawaited(load());
                  },
                ),
                ChoiceChip(
                  label: const Text('مخزون المنتجات'),
                  selected: showProducts,
                  onSelected: (_) {
                    setState(() => showProducts = true);
                    unawaited(load());
                  },
                ),
              ],
            ),
          if (inKitchen) ...[
            if (orders.isEmpty && !loading)
              const Text('ماكو طلبات مطبخ مفتوحة.'),
            for (final (index, order) in orders.indexed)
              Card(
                color: _tint(index),
                shape: _cardShape(index),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '${order['label']} • طلب ${order['id']}${order['paid'] == true ? ' • مدفوع' : ''}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      for (final raw in order['lines']) ...[
                        const Divider(),
                        Text(
                          '${raw['title']} × ${raw['quantity']} • ${prepStates[raw['state']]}',
                        ),
                        if ((raw['note'] as String).isNotEmpty)
                          Text(raw['note'] as String),
                        Wrap(
                          spacing: 8,
                          children: [
                            if (appPermissions.has('kitchen.prepare') &&
                                raw['state'] == 'queued')
                              FilledButton(
                                onPressed: changing
                                    ? null
                                    : () => transition(raw, 'preparing'),
                                child: const Text('بدء التحضير'),
                              ),
                            if (appPermissions.has('kitchen.prepare') &&
                                raw['state'] == 'preparing')
                              FilledButton(
                                onPressed: changing
                                    ? null
                                    : () => transition(raw, 'ready'),
                                child: const Text('جاهز'),
                              ),
                            if (appPermissions.has('kitchen.cancel') &&
                                raw['state'] != 'cancelled' &&
                                order['paid'] != true)
                              TextButton(
                                onPressed: changing
                                    ? null
                                    : () => transition(raw, 'cancelled'),
                                child: const Text('إلغاء الصنف'),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
          ] else if (canInventory && showProducts) ...[
            if (products.isEmpty && !loading)
              const Text('ماكو منتجات بالمخزن.'),
            for (final (index, product) in products.indexed)
              Card(
                color: _tint(index),
                shape: _cardShape(index),
                child: ListTile(
                  title: Text(product.name),
                  subtitle: Text(
                    product.variants.isNotEmpty
                        ? product.variants
                              .map((v) => '${v.name}: ${v.stockQuantity}')
                              .join('   •   ')
                        : product.stockQuantity <= 0
                        ? 'غير متوفر'
                        : 'المتاح ${product.stockQuantity}${product.isWeight ? ' غرام' : ''}',
                  ),
                  trailing: product.recipeStock
                      ? const Icon(Icons.receipt_long_outlined)
                      : null,
                ),
              ),
          ] else if (canInventory) ...[
            if (materials.isEmpty && !loading)
              const Text('أضف مادة أولية حتى تسجّل توريدها وتربطها بالوصفات.'),
            for (final (index, item) in materials.indexed)
              Card(
                color: _tint(index),
                shape: _cardShape(index),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    spacing: 16,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '${item['name']} • ${materialUnits[item['unit']]}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(
                        'المتاح ${(item['quantity'] as num) - (item['reserved'] as num)} • المحجوز ${item['reserved']}',
                      ),
                      TextButton(
                        onPressed: () => showMovements(item),
                        child: const Text('الحركة'),
                      ),
                      if (appPermissions.has('inventory.supply'))
                        OutlinedButton(
                          onPressed: changing
                              ? null
                              : () => materialDialog(item),
                          child: const Text('توريد'),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    ),
  );
}

class _MaterialDialog extends StatefulWidget {
  const _MaterialDialog({this.material, required this.save});
  final Map<String, dynamic>? material;
  final Future<void> Function(Map<String, dynamic>) save;

  @override
  State<_MaterialDialog> createState() => _MaterialDialogState();
}

class _MaterialDialogState extends State<_MaterialDialog> {
  final form = GlobalKey<FormState>();
  final fields = <String, String>{};
  late String unit = widget.material?['unit'] as String? ?? 'g';
  final key =
      '${ApiService.currentUser?.id}-${DateTime.now().microsecondsSinceEpoch}';
  bool saving = false;
  String? error;

  Future<void> submit() async {
    if (!form.currentState!.validate()) return;
    form.currentState!.save();
    setState(() => saving = true);
    try {
      await widget.save({...fields, 'unit': unit, 'receipt_key': key});
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted)
        setState(() {
          error = '$e';
          saving = false;
        });
    }
  }

  Widget field(
    String key,
    String label, {
    bool numeric = false,
    bool required = false,
  }) => TextFormField(
    decoration: InputDecoration(labelText: label),
    keyboardType: numeric
        ? const TextInputType.numberWithOptions(decimal: true)
        : TextInputType.text,
    validator: (text) =>
        required && (text?.trim().isEmpty ?? true) ? 'مطلوب' : null,
    onSaved: (text) =>
        fields[key] = (text == null || text.trim().isEmpty) && numeric
        ? '0'
        : (text ?? '').trim(),
  );

  @override
  Widget build(BuildContext context) {
    final material = widget.material;
    final options = switch (material?['unit']) {
      'g' => ['g', 'kg'],
      'ml' => ['ml', 'l'],
      'piece' => ['piece'],
      _ => ['g', 'ml', 'piece'],
    };
    return AlertDialog(
      title: Text(
        material == null ? 'إضافة مادة أولية' : 'توريد ${material['name']}',
      ),
      scrollable: true,
      content: SizedBox(
        width: 400,
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (material == null)
                field('name', 'اسم المادة', required: true)
              else
                field('quantity', 'الكمية', numeric: true, required: true),
              DropdownButtonFormField<String>(
                initialValue: unit,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'الوحدة'),
                items: [
                  for (final value in options)
                    DropdownMenuItem(
                      value: value,
                      child: Text(materialUnits[value]!),
                    ),
                ],
                onChanged: saving ? null : (value) => unit = value!,
              ),
              if (material != null) ...[
                field('total_cost', 'المبلغ المدفوع (د.ع)', numeric: true),
                field('note', 'ملاحظة أو مرجع الفاتورة'),
              ],
              if (error != null) Text(error!),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: saving ? null : () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: saving ? null : submit,
          child: const Text('حفظ'),
        ),
      ],
    );
  }
}
