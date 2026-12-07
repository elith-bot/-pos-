import 'package:flutter/material.dart';

import '../screens/inventory_kitchen_screen.dart' show materialUnits;
import '../services/api_service.dart';

Future<Map<String, dynamic>?> editProductRecipe(
  BuildContext context, {
  int? productId,
  required Map<String, String> portions,
  required bool weighted,
  Map<String, dynamic>? draft,
  bool? fixedRecipeStock,
  int? sourceProductId,
  Map<String, String> sourceKeys = const {},
}) async {
  final lookupId = productId ?? sourceProductId;
  final data = lookupId == null
      ? await ApiService.businessRequest('/api/inventory/materials')
      : await ApiService.businessRequest('/api/inventory/products/$lookupId');
  final initial = draft ?? data;
  if (!context.mounted) return null;
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (_) => _RecipeDialog(
      productId: productId,
      portions: portions,
      weighted: weighted,
      materials: List<Map<String, dynamic>>.from(data['materials'] as List),
      initial: {
        ...initial,
        if (sourceProductId != null && draft == null)
          'recipes': {
            for (final entry in sourceKeys.entries)
              entry.key: data['recipes']?[entry.value],
          },
        if (fixedRecipeStock != null) 'recipe_stock': fixedRecipeStock,
      },
      fixedRecipeStock: fixedRecipeStock,
    ),
  );
}

class _RecipeDialog extends StatefulWidget {
  const _RecipeDialog({
    required this.productId,
    required this.portions,
    required this.weighted,
    required this.materials,
    required this.initial,
    required this.fixedRecipeStock,
  });
  final int? productId;
  final Map<String, String> portions;
  final bool weighted;
  final List<Map<String, dynamic>> materials;
  final Map<String, dynamic> initial;
  final bool? fixedRecipeStock;

  @override
  State<_RecipeDialog> createState() => _RecipeDialogState();
}

class _RecipeDialogState extends State<_RecipeDialog> {
  final form = GlobalKey<FormState>();
  late bool recipeStock = widget.initial['recipe_stock'] == true;
  late bool prep = widget.initial['needs_prep'] == true;
  late final recipes = <String, Map<String, String>>{
    for (final key in widget.portions.keys)
      key: (widget.initial['recipes']?[key] as Map? ?? {}).map(
        (k, v) => MapEntry('$k', '$v'),
      ),
  };
  bool busy = false;
  String? error;

  Future<void> save() async {
    if (!form.currentState!.validate()) return;
    if (recipeStock && recipes.values.any((recipe) => recipe.isEmpty)) {
      setState(() => error = 'أدخل مادة واحدة على الأقل لكل قياس.');
      return;
    }
    final data = <String, dynamic>{
      'recipe_stock': recipeStock,
      'needs_prep': prep,
      'recipes': recipes,
    };
    if (widget.productId == null) {
      Navigator.pop(context, data);
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await ApiService.businessRequest(
        '/api/inventory/products/${widget.productId}',
        method: 'PUT',
        body: data,
      );
      if (mounted) Navigator.pop(context, data);
    } catch (e) {
      if (mounted)
        setState(() {
          busy = false;
          error = '$e';
        });
    }
  }

  Widget portion(MapEntry<String, String> portion) {
    final recipe = recipes[portion.key]!;
    final available = widget.materials.where(
      (row) => !recipe.containsKey('${row['id']}'),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(portion.value, style: Theme.of(context).textTheme.titleSmall),
          for (final material in widget.materials.where(
            (row) => recipe.containsKey('${row['id']}'),
          ))
            Row(
              key: ValueKey('${portion.key}/${material['id']}'),
              children: [
                Expanded(
                  child: TextFormField(
                    initialValue: recipe['${material['id']}'],
                    enabled: !busy,
                    decoration: InputDecoration(
                      labelText:
                          '${material['name']} (${materialUnits[material['unit']]})',
                    ),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    onChanged: (text) =>
                        recipe['${material['id']}'] = text.trim(),
                    validator: (text) {
                      final number = double.tryParse(text ?? '');
                      if (number == null || !number.isFinite || number <= 0)
                        return 'أدخل كمية موجبة';
                      return null;
                    },
                  ),
                ),
                IconButton(
                  tooltip: 'إزالة المادة',
                  onPressed: busy
                      ? null
                      : () =>
                            setState(() => recipe.remove('${material['id']}')),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
              ],
            ),
          if (available.isNotEmpty)
            DropdownButton<String>(
              hint: const Text('إضافة مادة للوصفة'),
              isExpanded: true,
              items: [
                for (final row in available)
                  DropdownMenuItem(
                    value: '${row['id']}',
                    child: Text(row['name'] as String),
                  ),
              ],
              onChanged: busy ? null : (id) => setState(() => recipe[id!] = ''),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('المخزون والتحضير'),
    scrollable: true,
    content: SizedBox(
      width: 500,
      child: Form(
        key: form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('يحتاج تحضير بالمطبخ'),
              value: prep,
              onChanged: busy ? null : (value) => setState(() => prep = value),
            ),
            if (widget.fixedRecipeStock == null)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('احتساب المخزون حسب الوصفة'),
                value: recipeStock,
                subtitle: Text(
                  widget.weighted
                      ? 'غيّر البيع من الوزن إلى الحصص لتفعيل الوصفة.'
                      : 'المتوفر ينحسب من المواد الأولية.',
                ),
                onChanged: busy || widget.weighted
                    ? null
                    : (value) => setState(() => recipeStock = value),
              ),
            if (recipeStock && widget.materials.isEmpty)
              const Text('أضف المواد الأولية من تبويب المخزن أولاً.'),
            if (recipeStock)
              for (final entry in widget.portions.entries) portion(entry),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('إلغاء'),
      ),
      FilledButton(
        onPressed: busy || (recipeStock && widget.weighted) ? null : save,
        child: const Text('حفظ'),
      ),
    ],
  );
}
