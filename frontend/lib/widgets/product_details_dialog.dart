import 'package:flutter/material.dart';
import '../models/product_model.dart';
import '../services/api_service.dart';
import 'menu_visibility_tile.dart';

class ProductDetailsDialog extends StatelessWidget {
  const ProductDetailsDialog({
    super.key,
    required this.product,
    required this.showPurchase,
    required this.showProfit,
    required this.showMenuOption,
    this.showRecipe = false,
    this.image,
    this.imageBuilder,
  });

  final ProductModel product;
  final bool showPurchase;
  final bool showProfit;
  final bool showMenuOption;
  final bool showRecipe;
  final Widget? image;
  final Widget? Function(String)? imageBuilder;

  String quantity(double value) => value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(2);
  String money(double value) => '${quantity(value)} د.ع';

  Widget detail(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(child: SelectableText(value.isEmpty ? '—' : value)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: AlertDialog(
      title: Text('تفاصيل المنتج: ${product.name}'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (image != null) SizedBox(height: 150, child: image),
              detail('اسم المنتج', product.name),
              detail('رقم المنتج', '${product.id}'),
              detail('التصنيف', product.category),
              detail('الباركود', product.barcode),
              detail('الوصف', product.description),
              detail('طريقة البيع', product.isWeight ? 'بالوزن' : 'بالعدد'),
              if (product.isWeight) ...[
                detail('وحدة التسعير', '${product.weightUnitGrams} غم'),
                detail(
                  'خطوة الوزن',
                  '${quantity(product.weightIncrementStep)} غم',
                ),
              ],
              if (!product.hasVariants || product.sharedPrices) ...[
                detail('سعر البيع', money(product.sellingPrice)),
                if (showPurchase)
                  detail('سعر الشراء', money(product.purchasePrice)),
                if (showProfit) detail('ربح الوحدة', money(product.unitProfit)),
              ],
              if (!product.hasVariants || product.sharedStock) ...[
                detail('المتاح', quantity(product.stockQuantity)),
                if (product.physicalStockQuantity != null)
                  detail(
                    'المخزون الفعلي',
                    quantity(product.physicalStockQuantity!),
                  ),
              ],
              detail('المخزون حسب الوصفة', product.recipeStock ? 'نعم' : 'لا'),
              detail('يتطلب تحضيراً', product.needsPrep ? 'نعم' : 'لا'),
              if (product.createdAt.isNotEmpty)
                detail('تاريخ الإنشاء', product.createdAt),
              if (product.hasVariants) ...[
                detail('الأسعار مشتركة', product.sharedPrices ? 'نعم' : 'لا'),
                detail('المخزون مشترك', product.sharedStock ? 'نعم' : 'لا'),
                const Divider(),
                Text(
                  'القياسات والخيارات',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                for (final variant in product.variants) ...[
                  const Divider(),
                  Text(
                    variant.name,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  if (variant.customImageUrl.isNotEmpty && imageBuilder != null)
                    SizedBox(
                      height: 120,
                      child: imageBuilder!(variant.customImageUrl),
                    ),
                  detail('الباركود', variant.barcode),
                  if (!product.sharedPrices) ...[
                    detail('سعر البيع', money(variant.sellingPrice)),
                    if (showPurchase)
                      detail('سعر الشراء', money(variant.purchasePrice)),
                    if (showProfit)
                      detail(
                        'ربح الوحدة',
                        money(variant.sellingPrice - variant.purchasePrice),
                      ),
                  ],
                  if (!product.sharedStock)
                    detail('المتاح', quantity(variant.stockQuantity)),
                  if (variant.physicalStockQuantity != null)
                    detail(
                      'المخزون الفعلي',
                      quantity(variant.physicalStockQuantity!),
                    ),
                  if (variant.description.isNotEmpty)
                    detail('الوصف', variant.description),
                  if (variant.customDescription.isNotEmpty &&
                      variant.customDescription != variant.description)
                    detail('الوصف المخصص', variant.customDescription),
                  for (final entry in variant.attributes.entries)
                    detail(entry.key, entry.value),
                ],
              ],
              if (showRecipe && (product.recipeStock || product.needsPrep))
                ProductRecipeDetails(product: product),
              if (showMenuOption) ...[
                const Divider(),
                MenuVisibilityTile(productId: product.id),
              ],
            ],
          ),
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

class ProductRecipeDetails extends StatefulWidget {
  const ProductRecipeDetails({super.key, required this.product});
  final ProductModel product;
  @override
  State<ProductRecipeDetails> createState() => _ProductRecipeDetailsState();
}

class _ProductRecipeDetailsState extends State<ProductRecipeDetails> {
  late final Future<Map<String, dynamic>> data = ApiService.businessRequest(
    '/api/inventory/products/${widget.product.id}',
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>>(
    future: data,
    builder: (context, snapshot) {
      if (snapshot.hasError) return const Text('تعذر تحميل تفاصيل الوصفة');
      if (!snapshot.hasData) return const LinearProgressIndicator();
      final recipes = snapshot.data!['recipes'] as Map? ?? {};
      final materials = {
        for (final row in snapshot.data!['materials'] as List)
          '${row['id']}': row,
      };
      final portions = widget.product.variants.isEmpty
          ? {'0': 'الحصة الواحدة'}
          : {for (final v in widget.product.variants) '${v.id}': v.name};
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(),
          Text(
            'الوصفة والتحضير',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          for (final portion in portions.entries)
            if (recipes[portion.key] is Map &&
                (recipes[portion.key] as Map).isNotEmpty) ...[
              Text(
                portion.value,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              for (final item in (recipes[portion.key] as Map).entries)
                Text(
                  '${materials[item.key]?['name'] ?? item.key} • ${item.value} ${materials[item.key]?['unit'] ?? ''}',
                ),
            ],
        ],
      );
    },
  );
}
