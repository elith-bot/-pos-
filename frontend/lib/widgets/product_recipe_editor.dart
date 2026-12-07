import 'package:flutter/material.dart';

import '../screens/inventory_kitchen_screen.dart' show materialUnits;
import '../services/api_service.dart';

Future<Map<String, dynamic>?> editProductRecipe(
  BuildContext context, {
  required int productId,
  required Map<String, String> portions,
  required bool weighted,
}) async {
  final data = await ApiService.businessRequest(
    '/api/inventory/products/$productId',
  );
  if (!context.mounted) return null;
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (_) => _RecipeDialog(
      productId: productId,
      portions: portions,
      weighted: weighted,
      materials: List<Map<String, dynamic>>.from(data['materials'] as List),
      initial: data,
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
  });
  final int productId;
  final Map<String, String> portions;
  final bool weighted;
  final List<Map<String, dynamic>> materials;
  final Map<String, dynamic> initial;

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
              for (final entry in widget.portions.entries)
                RecipePortionFields(
                  key: ValueKey(entry.key),
                  title: entry.value,
                  materials: widget.materials,
                  recipe: recipes[entry.key]!,
                  busy: busy,
                ),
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

class RecipePortionFields extends StatefulWidget {
  const RecipePortionFields({
    super.key,
    required this.title,
    required this.materials,
    required this.recipe,
    this.busy = false,
  });

  final String title;
  final List<Map<String, dynamic>> materials;
  final Map<String, String> recipe;
  final bool busy;

  @override
  State<RecipePortionFields> createState() => _RecipePortionFieldsState();
}

class _RecipePortionFieldsState extends State<RecipePortionFields> {
  @override
  Widget build(BuildContext context) {
    final recipe = widget.recipe;
    final available = widget.materials.where(
      (row) => !recipe.containsKey('${row['id']}'),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.title, style: Theme.of(context).textTheme.titleSmall),
          for (final material in widget.materials.where(
            (row) => recipe.containsKey('${row['id']}'),
          ))
            Row(
              key: ValueKey(material['id']),
              children: [
                Expanded(
                  child: TextFormField(
                    initialValue: recipe['${material['id']}'],
                    enabled: !widget.busy,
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
                  onPressed: widget.busy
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
              onChanged: widget.busy
                  ? null
                  : (id) => setState(() => recipe[id!] = ''),
            ),
        ],
      ),
    );
  }
}
