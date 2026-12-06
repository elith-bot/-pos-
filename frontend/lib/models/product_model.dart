class ProductVariantModel {
  final int? id;
  final int productId;
  final String name;
  final Map<String, String> attributes;
  final String barcode;
  final double purchasePrice;
  final double sellingPrice;
  final double stockQuantity;
  final double? physicalStockQuantity;
  final String imageUrl;
  final String description;
  final String customImageUrl;
  final String customDescription;

  ProductVariantModel({
    this.id,
    this.productId = 0,
    required this.name,
    this.attributes = const {},
    this.barcode = '',
    this.purchasePrice = 0.0,
    this.sellingPrice = 0.0,
    this.stockQuantity = 0.0,
    this.physicalStockQuantity,
    this.imageUrl = '',
    this.description = '',
    this.customImageUrl = '',
    this.customDescription = '',
  });

  factory ProductVariantModel.fromJson(Map<String, dynamic> json) {
    final rawAttrs = json['attributes'];
    final Map<String, String> parsedAttrs = {};
    if (rawAttrs is Map) {
      rawAttrs.forEach((k, v) {
        parsedAttrs[k.toString()] = v?.toString() ?? '';
      });
    }
    return ProductVariantModel(
      id: json['id'],
      productId: json['product_id'] ?? 0,
      name: json['name'] ?? '',
      attributes: parsedAttrs,
      barcode: json['barcode'] ?? '',
      purchasePrice: (json['purchase_price'] ?? 0.0).toDouble(),
      sellingPrice: (json['selling_price'] ?? 0.0).toDouble(),
      stockQuantity: (json['stock_quantity'] ?? 0.0).toDouble(),
      physicalStockQuantity: (json['physical_stock_quantity'] as num?)
          ?.toDouble(),
      imageUrl: json['image_url'] ?? '',
      description: json['description'] ?? '',
      customImageUrl: json['custom_image_url'] ?? '',
      customDescription: json['custom_description'] ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return {
      if (id != null) 'id': id,
      'name': name,
      'attributes': attributes,
      'barcode': barcode,
      'purchase_price': purchasePrice,
      'selling_price': sellingPrice,
      'stock_quantity': stockQuantity,
      'image_url': imageUrl,
      'description': description,
    };
  }
}

class ProductModel {
  final int id;
  final String name;
  final String imageUrl;
  final String description;
  final double purchasePrice;
  final double sellingPrice;
  final double unitProfit;
  final double stockQuantity;
  final double? physicalStockQuantity;
  final bool? physicalSharedStock;
  final bool recipeStock;
  final bool needsPrep;
  final String category;
  final String barcode;
  final bool isWeight;
  final int weightUnitGrams;
  final double weightIncrementStep;
  final bool hasVariants;
  final bool sharedStock;
  final bool sharedPrices;
  final List<ProductVariantModel> variants;
  final String createdAt;

  ProductModel({
    required this.id,
    required this.name,
    required this.imageUrl,
    this.description = '',
    required this.purchasePrice,
    required this.sellingPrice,
    required this.unitProfit,
    required this.stockQuantity,
    this.physicalStockQuantity,
    this.physicalSharedStock,
    this.recipeStock = false,
    this.needsPrep = false,
    required this.category,
    required this.barcode,
    required this.isWeight,
    required this.weightUnitGrams,
    required this.weightIncrementStep,
    this.hasVariants = false,
    this.sharedStock = false,
    this.sharedPrices = true,
    this.variants = const [],
    required this.createdAt,
  });

  factory ProductModel.fromJson(Map<String, dynamic> json) {
    final rawVariants = json['variants'];
    final List<ProductVariantModel> parsedVariants = rawVariants is List
        ? rawVariants
              .map(
                (v) =>
                    ProductVariantModel.fromJson(Map<String, dynamic>.from(v)),
              )
              .toList()
        : [];
    return ProductModel(
      id: json['id'] ?? 0,
      name: json['name'] ?? '',
      imageUrl: json['image_url'] ?? '',
      description: json['description'] ?? '',
      purchasePrice: (json['purchase_price'] ?? 0.0).toDouble(),
      sellingPrice: (json['selling_price'] ?? 0.0).toDouble(),
      unitProfit: (json['unit_profit'] ?? 0.0).toDouble(),
      stockQuantity: (json['stock_quantity'] ?? 0).toDouble(),
      physicalStockQuantity: (json['physical_stock_quantity'] as num?)
          ?.toDouble(),
      physicalSharedStock: json['physical_shared_stock'] as bool?,
      recipeStock: json['recipe_stock'] == true,
      needsPrep: json['needs_prep'] == true,
      category: json['category'] ?? 'عام',
      barcode: json['barcode'] ?? '',
      isWeight: json['is_weight'] ?? false,
      weightUnitGrams: json['weight_unit_grams'] ?? 1000,
      weightIncrementStep: (json['weight_increment_step'] ?? 100.0).toDouble(),
      hasVariants: json['has_variants'] ?? false,
      sharedStock: json['shared_stock'] ?? false,
      sharedPrices: json['shared_prices'] ?? true,
      variants: parsedVariants,
      createdAt: json['created_at'] ?? '',
    );
  }
}
