import 'package:flutter/material.dart';
import '../core/app_theme.dart';
import '../services/file_picker_helper.dart';

class VariantDraft {
  int? id;
  final TextEditingController nameCtrl;
  final TextEditingController barcodeCtrl;
  final TextEditingController purchaseCtrl;
  final TextEditingController sellingCtrl;
  final TextEditingController stockCtrl;
  final TextEditingController imageCtrl;
  final TextEditingController descriptionCtrl;
  Map<String, String> attributes;

  VariantDraft({
    this.id,
    String name = '',
    String barcode = '',
    double purchasePrice = 0,
    double sellingPrice = 0,
    double stockQuantity = 0,
    String imageUrl = '',
    String description = '',
    this.attributes = const {},
  }) : nameCtrl = TextEditingController(text: name),
       barcodeCtrl = TextEditingController(text: barcode),
       purchaseCtrl = TextEditingController(
         text: purchasePrice.toStringAsFixed(0),
       ),
       sellingCtrl = TextEditingController(
         text: sellingPrice.toStringAsFixed(0),
       ),
       stockCtrl = TextEditingController(
         text: stockQuantity == stockQuantity.toInt()
             ? stockQuantity.toInt().toString()
             : stockQuantity.toString(),
       ),
       imageCtrl = TextEditingController(text: imageUrl),
       descriptionCtrl = TextEditingController(text: description);

  void dispose() {
    nameCtrl.dispose();
    barcodeCtrl.dispose();
    purchaseCtrl.dispose();
    sellingCtrl.dispose();
    stockCtrl.dispose();
    imageCtrl.dispose();
    descriptionCtrl.dispose();
  }

  Map<String, dynamic> toJson(bool sharedStock, bool sharedPrices) => {
    if (id != null) 'id': id,
    'name': nameCtrl.text.trim(),
    'attributes': attributes,
    'barcode': barcodeCtrl.text.trim(),
    if (!sharedPrices) 'purchase_price': double.tryParse(purchaseCtrl.text) ?? 0.0,
    if (!sharedPrices) 'selling_price': double.tryParse(sellingCtrl.text) ?? 0.0,
    'stock_quantity': sharedStock ? 0.0 : (double.tryParse(stockCtrl.text) ?? 0.0),
    'image_url': imageCtrl.text.trim(),
    'description': descriptionCtrl.text.trim(),
  };
}

class _AttributeAxis {
  final TextEditingController keyCtrl;
  final TextEditingController valuesCtrl;

  _AttributeAxis({String keyName = '', String valuesText = ''})
    : keyCtrl = TextEditingController(text: keyName),
      valuesCtrl = TextEditingController(text: valuesText);

  void dispose() {
    keyCtrl.dispose();
    valuesCtrl.dispose();
  }
}

class ProductVariantsEditor extends StatefulWidget {
  final bool hasVariants;
  final bool sharedStock;
  final bool sharedPrices;
  final bool recipeStock;
  final bool weighted;
  final bool createAsSeparateProducts;
  final bool allowSplitProducts;
  final List<Map<String, dynamic>> variantTypes;
  final List<VariantDraft> drafts;
  final TextEditingController baseBarcodeCtrl;
  final Future<String?> Function(List<String>) onGenerateBarcode;
  final TextEditingController basePurchaseCtrl;
  final TextEditingController baseSellingCtrl;
  final ValueChanged<bool> onHasVariantsChanged;
  final ValueChanged<bool> onSharedStockChanged;
  final ValueChanged<bool> onSharedPricesChanged;
  final ValueChanged<bool>? onCreateAsSeparateProductsChanged;
  final VoidCallback? onDraftsChanged;
  final Future<bool> Function(String name, List<String> values)? onSaveVariantType;

  const ProductVariantsEditor({
    super.key,
    required this.hasVariants,
    required this.sharedStock,
    required this.sharedPrices,
    this.recipeStock = false,
    this.weighted = false,
    this.createAsSeparateProducts = false,
    this.allowSplitProducts = false,
    this.variantTypes = const [],
    required this.drafts,
    required this.baseBarcodeCtrl,
    required this.onGenerateBarcode,
    required this.basePurchaseCtrl,
    required this.baseSellingCtrl,
    required this.onHasVariantsChanged,
    required this.onSharedStockChanged,
    required this.onSharedPricesChanged,
    this.onCreateAsSeparateProductsChanged,
    this.onDraftsChanged,
    this.onSaveVariantType,
  });

  @override
  State<ProductVariantsEditor> createState() => _ProductVariantsEditorState();
}

class _ProductVariantsEditorState extends State<ProductVariantsEditor> {
  final List<_AttributeAxis> _axes = [
    _AttributeAxis(keyName: 'القياس', valuesText: ''),
  ];

  static const _axisPresets = [
    'القياس',
    'اللون',
    'الطعم',
    'النوع',
    'الشكل',
    'الطول × العرض',
  ];

  static const _clothingSizes = ['S', 'M', 'L', 'XL', 'XXL', '3XL', '4XL', '5XL'];

  List<String> get _availableTypeNames => {
        ..._axisPresets,
        ...widget.variantTypes
            .map((type) => '${type['name'] ?? ''}'.trim())
            .where((name) => name.isNotEmpty),
      }.toList();

  @override
  void dispose() {
    for (final axis in _axes) {
      axis.dispose();
    }
    super.dispose();
  }

  Future<String> _generateAutoBarcode() async {
    final barcode = await widget.onGenerateBarcode([
      widget.baseBarcodeCtrl.text.trim(),
      for (final draft in widget.drafts) draft.barcodeCtrl.text.trim(),
    ]);
    if (barcode == null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تعذر توليد الباركود. أعد المحاولة.')),
      );
    }
    return barcode ?? '';
  }

  Future<String> _initialBarcode() async => widget.baseBarcodeCtrl.text.trim().isEmpty
      ? ''
      : await _generateAutoBarcode();

  Future<void> _generateCombinations() async {
    final List<MapEntry<String, List<String>>> parsedAxes = [];
    for (final axis in _axes) {
      final k = axis.keyCtrl.text.trim();
      final rawVals = axis.valuesCtrl.text
          .split(RegExp(r'[,،\n]+'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (k.isNotEmpty && rawVals.isNotEmpty) {
        parsedAxes.add(MapEntry(k, rawVals));
      }
    }
    if (parsedAxes.isEmpty) return;

    List<Map<String, String>> combos = [{}];
    for (final axis in parsedAxes) {
      final List<Map<String, String>> next = [];
      for (final existing in combos) {
        for (final val in axis.value) {
          final copy = Map<String, String>.from(existing);
          copy[axis.key] = val;
          next.add(copy);
        }
      }
      combos = next;
    }

    final baseP = double.tryParse(widget.basePurchaseCtrl.text) ?? 0.0;
    final baseS = double.tryParse(widget.baseSellingCtrl.text) ?? 0.0;
    final existingNames = widget.drafts.map((d) => d.nameCtrl.text.trim()).toSet();

    for (final combo in combos) {
      final label = combo.values.join(' - ');
      if (!existingNames.add(label)) continue;
      final barcode = await _initialBarcode();
      if (!mounted) return;
      setState(() {
        widget.drafts.add(
          VariantDraft(
            name: label,
            barcode: barcode,
            attributes: combo,
            purchasePrice: baseP,
            sellingPrice: baseS,
            stockQuantity: 0,
          ),
        );
      });
    }
    widget.onDraftsChanged?.call();
  }

  Future<void> _saveAxisAsType(_AttributeAxis axis) async {
    final name = axis.keyCtrl.text.trim();
    final values = axis.valuesCtrl.text
        .split(RegExp(r'[,،\n]+'))
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList();
    if (name.isEmpty || widget.onSaveVariantType == null) return;
    final saved = await widget.onSaveVariantType!(name, values);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(saved ? 'تم حفظ نوع القياس «$name»' : 'تعذر حفظ نوع القياس')),
    );
  }

  Future<void> _addManualVariant() async {
    final availableTypes = _availableTypeNames;
    var selectedType = availableTypes.first;
    final valueCtrl = TextEditingController();
    final newTypeCtrl = TextEditingController();
    final route = DialogRoute<Map<String, String>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('إضافة قياس / متغير'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                value: selectedType,
                decoration: const InputDecoration(labelText: 'نوع القياس'),
                items: availableTypes
                    .map((type) => DropdownMenuItem(value: type, child: Text(type)))
                    .followedBy([const DropdownMenuItem(value: '__new__', child: Text('إنشاء نوع جديد'))]).toList(),
                onChanged: (value) => setDialogState(
                  () => selectedType = value ?? selectedType,
                ),
              ),
              const SizedBox(height: 10),
              if (selectedType == '__new__')
                TextField(controller: newTypeCtrl, decoration: const InputDecoration(labelText: 'اسم النوع الجديد')),
              if (selectedType != '__new__')
                Wrap(
                  spacing: 6,
                  children: widget.variantTypes
                      .where((type) => type['name'] == selectedType)
                      .expand((type) => (type['values'] as List? ?? const []))
                      .map((value) => ActionChip(label: Text('$value'), onPressed: () => valueCtrl.text = '$value'))
                      .toList(),
                ),
              TextField(
                controller: valueCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'القيمة (مثال: XL أو أحمر)',
                ),
                onSubmitted: (value) => Navigator.pop(dialogContext, {
                  'type': selectedType == '__new__' ? newTypeCtrl.text.trim() : selectedType,
                  'value': value.trim(),
                }),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, {
                'type': selectedType == '__new__' ? newTypeCtrl.text.trim() : selectedType,
                'value': valueCtrl.text.trim(),
              }),
              child: const Text('إضافة'),
            ),
          ],
        ),
      ),
    );
    final selected = await Navigator.of(context, rootNavigator: true).push(route);
    await route.completed;
    valueCtrl.dispose();
    newTypeCtrl.dispose();
    if (selected == null || (selected['value'] ?? '').isEmpty || (selected['type'] ?? '').isEmpty || !mounted) return;
    final saved = await widget.onSaveVariantType?.call(selected['type']!, [selected['value']!]) ?? false;
    if (!mounted) return;
    if (!saved) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تعذر حفظ نوع القياس أو قيمته')));
      return;
    }
    final baseP = double.tryParse(widget.basePurchaseCtrl.text) ?? 0.0;
    final baseS = double.tryParse(widget.baseSellingCtrl.text) ?? 0.0;
    final barcode = await _initialBarcode();
    if (!mounted) return;
    setState(() {
      widget.drafts.add(
        VariantDraft(
          name: selected['value']!,
          barcode: barcode,
          attributes: {selected['type']!: selected['value']!},
          purchasePrice: baseP,
          sellingPrice: baseS,
          stockQuantity: 0,
        ),
      );
    });
    widget.onDraftsChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              'إضافة قياسات / ألوان / طعم / أنواع متعددة',
              style: TextStyle(
                color: AppColors.textPrimary,
                fontWeight: FontWeight.bold,
                fontSize: AppSizes.fontMedium,
              ),
            ),
            subtitle: Text(
              'فعّل هذا الخيار إذا كان للمنتج قياسات أو صفات متعددة مع باركود اختياري لكل قياس',
              style: TextStyle(
                color: AppColors.textGray,
                fontSize: AppSizes.fontSmall,
              ),
            ),
            value: widget.hasVariants,
            activeColor: AppColors.primaryLight,
            onChanged: widget.onHasVariantsChanged,
          ),
          if (widget.hasVariants) ...[
            const Divider(),
            if (!widget.recipeStock)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'كمية مخزن مشتركة بين كل القياسات؟',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: AppSizes.fontMedium,
                  ),
                ),
                subtitle: Text(
                  widget.sharedStock
                      ? 'الكمية مشتركة: كل القياسات تسحب من الكمية الإجمالية للمنتج'
                      : 'كمية منفصلة: كل قياس له كمية مخزن مستقلة',
                  style: TextStyle(
                    color: AppColors.textGray,
                    fontSize: AppSizes.fontSmall,
                  ),
                ),
                value: widget.sharedStock,
                activeColor: AppColors.primaryLight,
                onChanged: widget.onSharedStockChanged,
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('سعر شراء وبيع مشترك بين كل القياسات؟'),
              subtitle: Text(widget.sharedPrices
                  ? 'الأسعار الرئيسية تُطبق تلقائياً على كل القياسات.'
                  : 'يمكن تحديد سعر شراء وبيع مستقلين لكل قياس.'),
              value: widget.sharedPrices,
              activeColor: AppColors.primaryLight,
              onChanged: widget.onSharedPricesChanged,
            ),
            if (widget.allowSplitProducts)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('إنشاء كل قياس كمنتج منفصل؟'),
                subtitle: Text(widget.createAsSeparateProducts
                    ? 'سيظهر كل قياس كبطاقة مستقلة في الكاشير؛ التصنيف والصورة والوصف تُنسخ تلقائياً عند غياب بيانات القياس.'
                    : 'يبقى المنتج بطاقة واحدة وتختار القياس منها.'),
                value: widget.createAsSeparateProducts,
                activeColor: AppColors.primaryLight,
                onChanged: widget.onCreateAsSeparateProductsChanged,
              ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _addManualVariant,
              icon: const Icon(Icons.playlist_add),
              label: const Text('إضافة قياس'),
            ),
            // Retained for compatibility while the simplified editor is used.
            Visibility(visible: false, child: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.border.withOpacity(0.7)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'منشئ القياسات المتعددة (يمكنك إضافة أكثر من سمة مثل: اللون + القياس):',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: AppSizes.fontSmall,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ...List.generate(_axes.length, (axisIdx) {
                    final axis = _axes[axisIdx];
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: _availableTypeNames.map((preset) {
                              return ActionChip(
                                label: Text(
                                  preset,
                                  style: const TextStyle(fontSize: 11),
                                ),
                                onPressed: () {
                                  setState(() => axis.keyCtrl.text = preset);
                                },
                              );
                            }).toList(),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              SizedBox(
                                width: 115,
                                child: TextField(
                                  controller: axis.keyCtrl,
                                  style: TextStyle(
                                    color: AppColors.textPrimary,
                                    fontSize: 13,
                                  ),
                                  decoration: const InputDecoration(
                                    labelText: 'السمة (قياس/لون...)',
                                    isDense: true,
                                    border: OutlineInputBorder(),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: TextField(
                                  controller: axis.valuesCtrl,
                                  style: TextStyle(
                                    color: AppColors.textPrimary,
                                    fontSize: 13,
                                  ),
                                  decoration: const InputDecoration(
                                    labelText: 'القيم مفصولة بفاصلة (أحمر, أزرق)',
                                    isDense: true,
                                    border: OutlineInputBorder(),
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: 'حفظ النوع والقيم للاستخدام لاحقاً',
                                icon: Icon(
                                  Icons.bookmark_add_outlined,
                                  color: AppColors.primaryLight,
                                ),
                                onPressed: () => _saveAxisAsType(axis),
                              ),
                              if (_axes.length > 1)
                                IconButton(
                                  icon: const Icon(
                                    Icons.close,
                                    color: Colors.redAccent,
                                    size: 18,
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      _axes[axisIdx].dispose();
                                      _axes.removeAt(axisIdx);
                                    });
                                  },
                                ),
                            ],
                          ),
                          if (axis.keyCtrl.text.trim() == 'القياس') ...[
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 4,
                              runSpacing: 4,
                              children: _clothingSizes.map((sz) {
                                return ActionChip(
                                  label: Text(
                                    '+ $sz',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  onPressed: () {
                                    final current = axis.valuesCtrl.text.trim();
                                    final parts = current
                                        .split(RegExp(r'[,،]+'))
                                        .map((e) => e.trim())
                                        .where((e) => e.isNotEmpty)
                                        .toList();
                                    if (!parts.contains(sz)) {
                                      parts.add(sz);
                                      axis.valuesCtrl.text = parts.join(', ');
                                    }
                                  },
                                );
                              }).toList(),
                            ),
                          ],
                        ],
                      ),
                    );
                  }),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () {
                          setState(() {
                            _axes.add(_AttributeAxis(keyName: 'اللون'));
                          });
                        },
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('إضافة سمة أخرى (لون/طعم/طول...)'),
                      ),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.button, foregroundColor: AppColors.onButton,
                        ),
                        onPressed: _generateCombinations,
                        icon: const Icon(
                          Icons.auto_awesome,
                          size: 16,
                          color: Colors.white,
                        ),
                        label: const Text(
                          'توليد التركيبات',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: _addManualVariant,
                        icon: const Icon(Icons.playlist_add, size: 16),
                        label: const Text('إضافة قياس / متغير'),
                      ),
                    ],
                  ),
                ],
              ),
            )),
            const SizedBox(height: 10),
            if (widget.drafts.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'لم تتم إضافة قياسات بعد.',
                  style: TextStyle(
                    color: AppColors.textGray,
                    fontSize: AppSizes.fontSmall,
                  ),
                ),
              )
            else
              ...List.generate(widget.drafts.length, (idx) {
                final d = widget.drafts[idx];
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: d.nameCtrl,
                              onChanged: (_) => widget.onDraftsChanged?.call(),
                              style: TextStyle(
                                color: AppColors.textPrimary,
                                fontSize: 13,
                              ),
                              decoration: const InputDecoration(
                                labelText: 'اسم القياس / الصفة',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: d.barcodeCtrl,
                              style: TextStyle(
                                color: AppColors.textPrimary,
                                fontSize: 13,
                              ),
                              decoration: const InputDecoration(
                                labelText: 'الباركود (اختياري / سكنر)',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            tooltip: 'توليد باركود تلقائي',
                            icon: Icon(
                              Icons.qr_code,
                              color: AppColors.primaryLight,
                              size: 20,
                            ),
                            onPressed: () async {
                              final original = d.barcodeCtrl.text;
                              final barcode = await _generateAutoBarcode();
                              if (mounted && widget.drafts.contains(d) &&
                                  d.barcodeCtrl.text == original && barcode.isNotEmpty) {
                                d.barcodeCtrl.text = barcode;
                              }
                            },
                          ),
                          IconButton(
                            tooltip: 'مسح باركود القياس',
                            icon: const Icon(Icons.backspace_outlined, size: 18),
                            onPressed: d.barcodeCtrl.clear,
                          ),
                          IconButton(
                            tooltip: 'حذف هذا القياس',
                            icon: const Icon(
                              Icons.delete_outline,
                              color: Colors.redAccent,
                              size: 20,
                            ),
                            onPressed: () {
                              setState(() {
                                widget.drafts[idx].dispose();
                                widget.drafts.removeAt(idx);
                              });
                              widget.onDraftsChanged?.call();
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      if (!widget.sharedPrices ||
                          (!widget.recipeStock && !widget.sharedStock)) Row(
                        children: [
                          if (!widget.sharedPrices) ...[
                          Expanded(
                            child: TextField(
                              controller: d.sellingCtrl,
                              keyboardType: TextInputType.number,
                              style: TextStyle(
                                color: AppColors.textPrimary,
                                fontSize: 13,
                              ),
                              decoration: const InputDecoration(
                                labelText: 'سعر البيع',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: TextField(
                              controller: d.purchaseCtrl,
                              keyboardType: TextInputType.number,
                              style: TextStyle(
                                color: AppColors.textPrimary,
                                fontSize: 13,
                              ),
                              decoration: const InputDecoration(
                                labelText: 'سعر الشراء',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          ],
                          if (!widget.recipeStock && !widget.sharedStock) ...[
                            const SizedBox(width: 6),
                            Expanded(
                              child: TextField(
                                controller: d.stockCtrl,
                                keyboardType: TextInputType.number,
                                style: TextStyle(
                                  color: AppColors.textPrimary,
                                  fontSize: 13,
                                ),
                                decoration: InputDecoration(
                                  labelText: widget.weighted ? 'الوزن (غم)' : 'الكمية',
                                  isDense: true,
                                  border: const OutlineInputBorder(),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: d.descriptionCtrl,
                              maxLines: 2,
                              style: TextStyle(color: AppColors.textPrimary, fontSize: 13),
                              decoration: const InputDecoration(
                                labelText: 'وصف خاص لهذا القياس (اختياري)',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: 'إضافة صورة خاصة للقياس',
                            icon: Icon(d.imageCtrl.text.trim().isEmpty ? Icons.add_photo_alternate_outlined : Icons.photo, color: AppColors.primaryLight),
                            onPressed: () async {
                              final image = await FilePickerHelper.pickImageAsBase64();
                              if (image != null && image.isNotEmpty && mounted) {
                                setState(() => d.imageCtrl.text = image);
                              }
                            },
                          ),
                          if (d.imageCtrl.text.trim().isNotEmpty)
                            IconButton(
                              tooltip: 'حذف صورة القياس',
                              icon: const Icon(Icons.hide_image_outlined, color: Colors.redAccent),
                              onPressed: () => setState(() => d.imageCtrl.clear()),
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              }),
          ],
        ],
        ),
      ),
    );
  }
}
