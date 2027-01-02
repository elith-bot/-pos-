import '../services/system_settings_service.dart';
import '../widgets/product_recipe_editor.dart';
import '../widgets/menu_visibility_tile.dart';
import '../widgets/product_details_dialog.dart';

import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'dart:async';
import 'package:flutter/services.dart';
import '../core/app_theme.dart';
import '../services/theme_service.dart';
import '../services/file_picker_helper.dart';
import '../models/product_model.dart';
import '../models/cart_item_model.dart';
import '../services/api_service.dart';
import '../services/pending_checkout.dart';
import '../services/permissions_service.dart';
import '../widgets/product_masonry.dart';
import '../widgets/product_photo_body.dart';
import '../widgets/export_menu.dart';
import '../widgets/product_variants_editor.dart';
import '../widgets/sale_receipt_dialog.dart';
import 'timed_games_screen.dart';

enum _ProductQuantityMode {
  count('كمية عددية'),
  weight('وزن'),
  recipe('حسب المواد الأولية');

  const _ProductQuantityMode(this.label);
  final String label;
}

List<VariantDraft> _namedMeasurements(
  bool enabled,
  List<VariantDraft> drafts,
) => enabled
    ? drafts.where((draft) => draft.nameCtrl.text.trim().isNotEmpty).toList()
    : [];

class _ProductQuantityDraft {
  _ProductQuantityDraft({this.product})
    : mode = product?.recipeStock == true
          ? _ProductQuantityMode.recipe
          : product?.isWeight == true
          ? _ProductQuantityMode.weight
          : _ProductQuantityMode.count;

  final ProductModel? product;
  _ProductQuantityMode mode;
  late bool needsPrep = product?.needsPrep ?? false;
  final recipes = <VariantDraft?, Map<String, String>>{};
  Future<List<Map<String, dynamic>>>? materials;
  bool _materialsLoaded = false;
  Map<String, dynamic> _originalRecipes = {};

  bool get isWeight => mode == _ProductQuantityMode.weight;
  bool get recipeStock => mode == _ProductQuantityMode.recipe;

  Future<List<Map<String, dynamic>>> loadMaterials() async {
    final path = product == null
        ? '/api/inventory/materials'
        : '/api/inventory/products/${product!.id}';
    final data = await ApiService.businessRequest(path);
    final materials = List<Map<String, dynamic>>.from(
      data['materials'] as List,
    );
    _originalRecipes = Map<String, dynamic>.from(data['recipes'] as Map? ?? {});
    _materialsLoaded = true;
    return materials;
  }

  Map<String, String> recipeFor(VariantDraft? draft) =>
      recipes.putIfAbsent(draft, () {
        final key = draft == null ? '0' : '${draft.id}';
        return (_originalRecipes[key] as Map? ?? {}).map(
          (k, v) => MapEntry('$k', '$v'),
        );
      });

  bool canSave(List<VariantDraft> measurements) =>
      !recipeStock ||
      _materialsLoaded &&
          _portions(measurements).every((draft) {
            final recipe = recipeFor(draft);
            return recipe.isNotEmpty &&
                recipe.values.every((text) {
                  final number = double.tryParse(text);
                  return number != null && number.isFinite && number > 0;
                });
          });

  Map<String, dynamic>? configForSave(List<VariantDraft> measurements) {
    if (!recipeStock &&
        product?.recipeStock != true &&
        needsPrep == (product?.needsPrep ?? false)) {
      return null;
    }
    return {
      'recipe_stock': recipeStock,
      'needs_prep': needsPrep,
      'recipes': {
        if (recipeStock)
          for (final (index, draft) in _portions(measurements).indexed)
            '$index': recipeFor(draft),
      },
    };
  }

  List<VariantDraft?> _portions(List<VariantDraft> measurements) =>
      measurements.isEmpty ? [null] : measurements;
}

class _ProductRecipeFields extends StatefulWidget {
  const _ProductRecipeFields({
    required this.quantity,
    required this.measurements,
    required this.hasVariants,
  });

  final _ProductQuantityDraft quantity;
  final List<VariantDraft> measurements;
  final bool hasVariants;

  @override
  State<_ProductRecipeFields> createState() => _ProductRecipeFieldsState();
}

class _ProductRecipeFieldsState extends State<_ProductRecipeFields> {
  @override
  Widget build(BuildContext context) {
    final quantity = widget.quantity;
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: quantity.materials ??= quantity.loadMaterials(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return TextButton.icon(
            onPressed: () =>
                setState(() => quantity.materials = quantity.loadMaterials()),
            icon: const Icon(Icons.refresh),
            label: const Text('تعذّر تحميل المواد الأولية. إعادة المحاولة'),
          );
        }
        if (!snapshot.hasData) return const LinearProgressIndicator();
        final materials = snapshot.data!;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('المواد الأولية والوصفة'),
            if (materials.isEmpty)
              const Text('أضف المواد الأولية من تبويب المخزن أولاً.')
            else if (widget.hasVariants && widget.measurements.isEmpty)
              const Text('أضف أسماء القياسات أدناه حتى تحدد وصفة كل قياس.')
            else
              for (final draft in quantity._portions(widget.measurements))
                RecipePortionFields(
                  key: ObjectKey(draft ?? quantity),
                  title: draft?.nameCtrl.text.trim() ?? 'الحصة الواحدة',
                  materials: materials,
                  recipe: quantity.recipeFor(draft),
                ),
          ],
        );
      },
    );
  }
}

Widget _productQuantityFields(
  BuildContext context, {
  required _ProductQuantityDraft quantity,
  required bool canEditRecipe,
  required bool showStock,
  required TextEditingController stockCtrl,
  required TextEditingController weightUnitCtrl,
  required TextEditingController weightIncCtrl,
  required bool editing,
  required ValueChanged<_ProductQuantityMode> onChanged,
}) {
  InputDecoration decoration(String label) => InputDecoration(
    labelText: label,
    labelStyle: TextStyle(color: AppColors.textGray),
    filled: true,
    fillColor: AppColors.background,
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
  );

  Widget numberField(String label, TextEditingController controller) =>
      TextField(
        controller: controller,
        textInputAction: TextInputAction.next,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        style: TextStyle(color: AppColors.textPrimary),
        decoration: decoration(label),
      );

  final narrow = MediaQuery.sizeOf(context).width < 640;
  Widget fields(Widget first, Widget second) => narrow
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [first, const SizedBox(height: 10), second],
        )
      : Row(
          children: [
            Expanded(child: first),
            const SizedBox(width: 8),
            Expanded(child: second),
          ],
        );
  final picker = DropdownButtonFormField<_ProductQuantityMode>(
    key: const ValueKey('product-quantity-mode'),
    initialValue: quantity.mode,
    isExpanded: true,
    decoration: decoration('طريقة تحديد الكمية'),
    items: [
      for (final mode in _ProductQuantityMode.values)
        if (canEditRecipe ||
            mode != _ProductQuantityMode.recipe ||
            quantity.recipeStock)
          DropdownMenuItem(value: mode, child: Text(mode.label)),
    ],
    onChanged: quantity.recipeStock && !canEditRecipe
        ? null
        : (mode) {
            if (mode != null) onChanged(mode);
          },
  );
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (showStock && !quantity.recipeStock)
        fields(
          picker,
          numberField(
            quantity.isWeight
                ? (editing ? 'الوزن في المخزن (غم)' : 'الوزن الأولي (غم)')
                : (editing ? 'الكمية في المخزن' : 'الكمية الأولية'),
            stockCtrl,
          ),
        )
      else
        picker,
      if (quantity.isWeight) ...[
        const SizedBox(height: 10),
        fields(
          numberField('وحدة سعر البيع (غم)', weightUnitCtrl),
          numberField('خطوة الوزن (+/-)', weightIncCtrl),
        ),
      ],
    ],
  );
}

class _KitchenNoteDialog extends StatefulWidget {
  const _KitchenNoteDialog();

  @override
  State<_KitchenNoteDialog> createState() => _KitchenNoteDialogState();
}

class _KitchenNoteDialogState extends State<_KitchenNoteDialog> {
  String note = '';

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('إرسال للمطبخ'),
    content: TextField(
      maxLength: 255,
      onChanged: (value) => note = value,
      decoration: const InputDecoration(labelText: 'ملاحظة للتحضير (اختياري)'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('إلغاء'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, note.trim()),
        child: const Text('إرسال'),
      ),
    ],
  );
}

class PosScreen extends StatefulWidget {
  const PosScreen({super.key, this.startOnTables = false});

  final bool startOnTables;

  @override
  State<PosScreen> createState() => PosScreenState();
}

class PosScreenState extends State<PosScreen> {
  static const double _cartDesignWidth = 390;
  static const double _cartReferencePixelRatio = 1.5;
  static const double _minimumProductsWidth = 650;
  static const double _widePagePadding = 22;
  static const double _columnGap = 16;

  double? _customTotalSellingPrice;
  List<ProductModel> _products = [];
  int _productLoad = 0;
  final ValueNotifier<List<CartItemModel>> _cartNotifier = ValueNotifier([]);
  List<CartItemModel> get _cart => _cartNotifier.value;

  bool _isLoading = true;
  String _searchQuery = '';
  String _selectedProductCategory = 'الكل';
  List<String> _productCategories = const ['الكل'];
  double? _minPrice;
  double? _maxPrice;
  int? _minStock;

  final ValueNotifier<double> _globalDiscountNotifier = ValueNotifier(0.0);
  double get _globalDiscount => _globalDiscountNotifier.value;
  set _globalDiscount(double val) => _globalDiscountNotifier.value = val;

  // Stores product card quantities (default 0 for each product)
  final ValueNotifier<Map<int, double>> _cardQuantitiesNotifier = ValueNotifier(
    {},
  );
  Map<int, double> get _cardQuantities => _cardQuantitiesNotifier.value;

  // Controllers map to preserve focus while typing numbers
  final Map<String, TextEditingController> _controllers = {};

  int _selectedTabIndex = 0;
  bool _showTableGames = false;
  List<Map<String, dynamic>> _tableGames = [];
  final Map<int, Map<String, dynamic>> _directGames = {};
  Iterable<Map<String, dynamic>> get _saleGames =>
      _activeTable == null ? _directGames.values : _tableGames;
  int get _gameCheckoutAmount => _saleGames
      .where(
        (session) => session['running'] != true && session['paused'] != true,
      )
      .fold(0, (amount, session) => amount + (session['amount'] as int));
  List<Map<String, dynamic>> _tables = [];
  bool _isLoadingTables = false;
  Map<String, dynamic>? _activeTable;

  Timer? _searchDebounce;
  Timer? _saveDebounce;
  bool _busy = false;
  PendingCheckout? _pendingCheckout;
  Map<String, dynamic>? _lastReceipt;
  String? _lastReceiptScope;
  String? _checkoutMessage;
  Future<String>? _checkoutTarget;
  Timer? _checkoutTimer;
  bool _sendingCheckout = false;
  bool _offlineSalesAllowed = false;
  String? _tableRevision;
  String? _kitchenRequestId;
  String? _kitchenRequestSnapshot;
  Map<(int, int), double> _sentToKitchen = {};
  String? _kitchenStatus;
  bool _hasDirectDraft = false;
  static const _kitchenSection = 3;
  Timer? _kitchenQueueTimer;
  List<Map<String, dynamic>> _kitchenQueue = [];
  String? _kitchenQueueError;
  bool _loadingKitchenQueue = false;
  bool get _showKitchenQueue =>
      SystemSettingsService.kitchenEnabled &&
      appPermissions.has('kitchen.send');
  Future<bool> _saveTail = Future.value(true);
  void _notice(String text) {
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<bool> prepareToLeave() async {
    if (_busy) return false;
    _saveDebounce?.cancel();
    if (_activeTable == null) return true;
    setState(() => _busy = true);
    final ok = await _queueSave();
    if (mounted) setState(() => _busy = false);
    return ok;
  }

  Future<bool> _queueSave() {
    if (_activeTable == null) return Future.value(true);
    final id = _activeTable!['id'] as int;
    final items = _cart
        .map(
          (i) => CartItemModel(
            product: i.product,
            variant: i.variant,
            quantity: i.quantity,
            unitPurchasePrice: i.unitPurchasePrice,
            unitSellingPrice: i.unitSellingPrice,
            discount: i.discount,
          ),
        )
        .toList();
    final discount = _globalDiscount;
    _saveTail = _saveTail.then((_) async {
      final result = await ApiService.saveTableOrder(
        id,
        items,
        globalDiscount: discount,
        revision: _tableRevision,
      );
      if (result == null) {
        _notice('لم تُحفظ الطاولة: ${ApiService.lastError}');
        return false;
      }
      if (_activeTable?['id'] == id) {
        _tableRevision = result['revision'] as String?;
      }
      return true;
    });
    return _saveTail;
  }

  void _debouncedSaveTableOrder() {
    if (_activeTable == null) return;
    if (_saveDebounce?.isActive ?? false) _saveDebounce!.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 500), () {
      if (_activeTable != null) {
        _queueSave();
      }
    });
  }

  Future<void> _returnToTables() async {
    if (_busy) return;
    setState(() => _busy = true);
    if (_activeTable != null) {
      _saveDebounce?.cancel();
      if (!await _queueSave()) {
        if (mounted) setState(() => _busy = false);
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (_activeTable?['game_station_id'] != null) _showTableGames = true;
      _activeTable = null;
      _cartNotifier.value = [];
      _cardQuantitiesNotifier.value = {};
      _globalDiscount = 0.0;
      _customTotalSellingPrice = null;
      _selectedTabIndex = 1;
      _sentToKitchen = {};
      _kitchenStatus = null;
    });
    await _loadTables();
  }

  TextEditingController _getController(String key, String initialText) {
    if (!_controllers.containsKey(key)) {
      _controllers[key] = TextEditingController(text: initialText);
    } else {
      final ctrl = _controllers[key]!;
      // Only sync if text changed from outside and field isn't focused
      if (ctrl.text != initialText && !ctrl.selection.isValid) {
        ctrl.text = initialText;
      }
    }
    return _controllers[key]!;
  }

  String _formatQty(double qty) {
    if (qty == qty.toInt()) return qty.toInt().toString();
    return qty.toStringAsFixed(2).replaceAll(RegExp(r'([.]*0+)(?!.*\d)'), '');
  }

  @override
  void dispose() {
    SystemSettingsService.revision.removeListener(_settingsChanged);
    _productSearch.dispose();
    _searchDebounce?.cancel();
    _kitchenQueueTimer?.cancel();
    _checkoutTimer?.cancel();
    _saveDebounce?.cancel();
    ThemeService.themeModeNotifier.removeListener(_onThemeChanged);
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    for (var ctrl in _controllers.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

  String _barcodeBuffer = '';
  DateTime? _lastKeyPress;

  bool _handleKeyEvent(KeyEvent event) {
    if (_busy ||
        !TickerMode.of(context) ||
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<EditableText>() !=
            null)
      return false;
    if (event is KeyDownEvent) {
      final isEnter = event.logicalKey == LogicalKeyboardKey.enter;
      const characterGap = Duration(milliseconds: 80);
      const enterGap = Duration(milliseconds: 500);
      final now = DateTime.now();
      if (_lastKeyPress != null &&
          now.difference(_lastKeyPress!) >
              (isEnter ? enterGap : characterGap)) {
        _barcodeBuffer = '';
      }
      _lastKeyPress = now;

      if (isEnter) {
        if (_barcodeBuffer.isNotEmpty) {
          _handleBarcodeScanned(_barcodeBuffer.trim());
          _barcodeBuffer = '';
          return true;
        }
      } else if (event.character != null) {
        _barcodeBuffer += event.character!;
      }
    }
    return false;
  }

  void _handleBarcodeScanned(String barcode) async {
    ProductModel? product;
    ProductVariantModel? matchedVariant;

    for (final p in _products) {
      for (final v in p.variants) {
        if (v.barcode == barcode) {
          product = p;
          matchedVariant = v;
          break;
        }
      }
      if (product != null) break;
      if (p.barcode == barcode) {
        product = p;
        break;
      }
    }

    if (product == null) {
      final res = await ApiService.getProductAndVariantByBarcode(barcode);
      if (res != null) {
        product = res['product'] as ProductModel?;
        matchedVariant = res['variant'] as ProductVariantModel?;
      }
    }

    if (product != null) {
      if (matchedVariant == null &&
          product.hasVariants &&
          product.variants.isNotEmpty) {
        _showVariantPickerDialog(product);
        return;
      }
      double currentQty =
          _cart
              .where(
                (i) =>
                    i.product.id == product!.id &&
                    i.variant?.id == matchedVariant?.id,
              )
              .firstOrNull
              ?.quantity ??
          0.0;
      double increment = product.isWeight ? product.weightIncrementStep : 1.0;
      _updateProductQuantity(
        product,
        currentQty + increment,
        variant: matchedVariant,
      );

      if (mounted) {
        final label = matchedVariant != null
            ? '${product.name} (${matchedVariant.name})'
            : product.name;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('تم إضافة $label للسلة'),
            backgroundColor: Colors.green,
            duration: const Duration(seconds: 1),
          ),
        );
      }
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('المنتج غير موجود، يرجى إضافته.'),
            backgroundColor: Colors.orange,
            duration: Duration(seconds: 2),
          ),
        );
      }
      if (appPermissions.canManageProducts)
        _showAddProductDialog(initialBarcode: barcode);
    }
  }

  void _onThemeChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    if (widget.startOnTables) _selectedTabIndex = 1;
    _initializeCheckout();
    unawaited(
      _loadProducts().then(
        (_) => _refreshKitchenDraft(restore: _pendingCheckout == null),
      ),
    );
    _loadTables();
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
    ThemeService.themeModeNotifier.addListener(_onThemeChanged);
    SystemSettingsService.revision.addListener(_settingsChanged);
  }

  void _settingsChanged() {
    if (!mounted) return;
    setState(() {
      if (!SystemSettingsService.visible('games')) _showTableGames = false;
      if (!SystemSettingsService.visible('tables') && _selectedTabIndex == 1)
        _selectedTabIndex = 0;
      if (!_showKitchenQueue && _selectedTabIndex == _kitchenSection) {
        _kitchenQueueTimer?.cancel();
        _selectedTabIndex = 0;
      }
    });
  }

  Future<void> _loadTables() async {
    setState(() => _isLoadingTables = true);
    final tables = await ApiService.getTables();
    if (mounted) {
      setState(() {
        _tables = tables;
        _isLoadingTables = false;
      });
    }
  }

  Future<void> _transferAccount() async {
    if (_busy || _pendingCheckout != null || !appPermissions.has('tables.edit'))
      return;
    final sourceId = _activeTable?['id'] as int?;
    _saveDebounce?.cancel();
    if (sourceId != null && !await _queueSave()) return;
    if (!mounted) return;
    final sourceSnapshot = sourceId == null
        ? null
        : await ApiService.getTableOrder(sourceId);
    if (!mounted) return;
    if (sourceId != null && sourceSnapshot == null) {
      _notice('تعذر تحميل الحساب.');
      return;
    }
    final destinations = _tables.where((t) => t['id'] != sourceId).toList();
    if (destinations.isEmpty) {
      _notice('ماكو طاولة أو جهاز متاح للنقل.');
      return;
    }
    final lines = List<CartItemModel>.from(_cart);
    final games = List<Map<String, dynamic>>.from(_saleGames);
    if (lines.isEmpty && games.isEmpty) {
      _notice('الحساب فارغ.');
      return;
    }
    int? destinationId;
    bool partial = false;
    final indices = Set<int>.from(List.generate(lines.length, (i) => i));
    final gameIds = games.map((g) => g['id'] as int).toSet();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('نقل ودمج الحساب'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<int>(
                    decoration: const InputDecoration(
                      labelText: 'الطاولة أو الجهاز المستلم',
                    ),
                    value: destinationId,
                    items: [
                      for (final t in destinations)
                        DropdownMenuItem<int>(
                          value: t['id'] as int,
                          child: Text(
                            "${t['name']} • ${t['is_active'] == true ? 'مشغول، يندمج الحساب' : 'فارغ'}",
                          ),
                        ),
                    ],
                    onChanged: (value) => update(() => destinationId = value),
                  ),
                  SwitchListTile(
                    title: const Text('نقل جزئي'),
                    subtitle: const Text('اختيار منتجات وجلسات محددة'),
                    value: partial,
                    onChanged: (value) => update(() {
                      partial = value;
                      indices
                        ..clear()
                        ..addAll(List.generate(lines.length, (i) => i));
                      gameIds
                        ..clear()
                        ..addAll(games.map((g) => g['id'] as int));
                    }),
                  ),
                  if (partial) ...[
                    for (var i = 0; i < lines.length; i++)
                      CheckboxListTile(
                        title: Text(
                          '${lines[i].displayName} × ${lines[i].quantity}',
                        ),
                        value: indices.contains(i),
                        onChanged: (v) => update(
                          () => v == true ? indices.add(i) : indices.remove(i),
                        ),
                      ),
                    for (final game in games)
                      CheckboxListTile(
                        title: Text(
                          '${game['name']} • ${game['minutes']} دقيقة',
                        ),
                        value: gameIds.contains(game['id']),
                        onChanged: (v) => update(
                          () => v == true
                              ? gameIds.add(game['id'] as int)
                              : gameIds.remove(game['id'] as int),
                        ),
                      ),
                  ],
                  const Text('إذا الوجهة بيها حساب، تنضاف العناصر إليه.'),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('رجوع'),
            ),
            FilledButton(
              onPressed:
                  destinationId == null || (indices.isEmpty && gameIds.isEmpty)
                  ? null
                  : () => Navigator.pop(dialogContext, true),
              child: const Text('تأكيد النقل'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final destination = await ApiService.getTableOrder(destinationId!);
      if (destination == null) {
        throw Exception('تعذر تحميل الحسابات.');
      }
      final result = await ApiService.businessRequest(
        '/api/tables/$destinationId/order',
        method: 'POST',
        body: {
          'operation': 'transfer',
          'source_id': sourceId,
          'destination_id': destinationId,
          'revisions': {
            '$destinationId': destination['revision'],
            if (sourceId != null) '$sourceId': sourceSnapshot!['revision'],
          },
          if (sourceId == null) 'items': lines.map((i) => i.toJson()).toList(),
          if (sourceId == null) 'global_discount': _globalDiscount,
          'indices': indices.toList(),
          'session_ids': gameIds.toList(),
        },
      );
      if (!mounted) return;
      if (sourceId == null) {
        final remaining = [
          for (var i = 0; i < lines.length; i++)
            if (!indices.contains(i)) lines[i],
        ];
        _cartNotifier.value = remaining;
        _globalDiscount = (result['remaining_discount'] as num).toDouble();
        for (final id in gameIds) {
          _directGames.remove(id);
        }
      } else {
        _activeTable = null;
        _cartNotifier.value = [];
        _globalDiscount = 0;
        _tableGames = [];
        _selectedTabIndex = 1;
      }
      await _loadTables();
      _notice('تم نقل الحساب بنجاح.');
    } catch (error) {
      if (mounted) _notice(error.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openTable(Map<String, dynamic> table) async {
    if (_pendingCheckout?.body['table_id'] == table['id']) {
      _notice('حساب هذه الطاولة بانتظار التأكيد أو المراجعة.');
      return;
    }
    if (_busy) return;
    if (!await prepareToLeave()) return;
    if (_activeTable == null &&
        (_cart.isNotEmpty || _hasDirectDraft || _directGames.isNotEmpty)) {
      _notice('أكمل أو امسح سلة البيع المباشر قبل فتح طاولة.');
      return;
    }
    setState(() => _busy = true);
    final orderData = await ApiService.getTableOrder(table['id']);

    if (!mounted) return;
    if (orderData == null) {
      setState(() => _busy = false);
      _notice(ApiService.lastError);
      return;
    }
    _activeTable = null;
    _cartNotifier.value = [];
    _cardQuantitiesNotifier.value = {};
    _globalDiscount = 0.0;
    _customTotalSellingPrice = null;
    _tableRevision = orderData['revision'] as String?;
    _tableGames = List<Map<String, dynamic>>.from(
      orderData['game_sessions'] as List? ?? [],
    );
    _sentToKitchen = {};
    _kitchenStatus = null;

    if (orderData['has_order'] == true) {
      final snapshot = orderData['order']['cart_state'];
      _restoreCart(snapshot ?? {'items': orderData['order']['items']});
    }
    setState(() {
      _busy = false;
      _activeTable = table;
      _selectedTabIndex = 0;
      _isLoading = false;
    });
    await _refreshKitchenDraft();
  }

  void _restoreCart(Map<String, dynamic> snapshot) {
    final items = snapshot['items'] as List;
    _globalDiscount = (snapshot['global_discount'] as num?)?.toDouble() ?? 0;
    for (var item in items) {
      ProductModel product;
      try {
        product = _products.firstWhere((p) => p.id == item['product_id']);
      } catch (_) {
        product = ProductModel(
          id: item['product_id'],
          name: item['product_name'],
          barcode: '',
          imageUrl: '',
          purchasePrice: 0,
          sellingPrice:
              ((item['unit_selling_price'] ?? item['unit_price']) as num)
                  .toDouble(),
          unitProfit: 0.0,
          stockQuantity: 0,
          category: 'عام',
          isWeight: item['is_weight'] == true,
          weightUnitGrams: item['weight_unit_grams'] ?? 1000,
          weightIncrementStep: 100,
          createdAt: DateTime.now().toIso8601String(),
        );
      }

      final variant = product.variants
          .where((v) => v.id == item['variant_id'])
          .firstOrNull;
      _cartNotifier.value = List.from(_cartNotifier.value)
        ..add(
          CartItemModel(
            product: product,
            variant: variant,
            quantity: (item['quantity'] as num).toDouble(),
            unitPurchasePrice: variant?.purchasePrice ?? product.purchasePrice,
            unitSellingPrice:
                ((item['unit_selling_price'] ?? item['unit_price']) as num)
                    .toDouble(),
            discount: (item['discount'] as num?)?.toDouble() ?? 0,
          ),
        );
      _cardQuantitiesNotifier.value = Map.from(_cardQuantitiesNotifier.value)
        ..[product.id] = (item['quantity'] as num).toDouble();
    }
  }

  Future<void> _refreshKitchenDraft({bool restore = false}) async {
    if (!mounted || !appPermissions.has('kitchen.send')) return;
    final tableId = _activeTable?['id'];
    try {
      final result = await ApiService.businessRequest(
        '/api/kitchen/draft',
        query: {if (tableId != null) 'table_id': '$tableId'},
      );
      if (!mounted || _activeTable?['id'] != tableId) return;
      final sent = <(int, int), double>{};
      final states = <String>{};
      for (final item in result['sent'] as List) {
        states.add(item['state'] as String);
        final key = (item['product_id'] as int, item['variant_id'] as int);
        sent.update(
          key,
          (quantity) => quantity + (item['quantity'] as num).toDouble(),
          ifAbsent: () => (item['quantity'] as num).toDouble(),
        );
      }
      setState(() {
        _sentToKitchen = sent;
        _kitchenStatus = states.isEmpty
            ? null
            : 'طلب ${result['ticket_id']} • ${states.contains('queued')
                  ? 'بانتظار التحضير'
                  : states.contains('preparing')
                  ? 'قيد التحضير'
                  : 'جاهز'}';
        if (tableId == null) _hasDirectDraft = result['draft'] != null;
        if (restore &&
            tableId == null &&
            _cart.isEmpty &&
            result['draft'] is Map<String, dynamic>) {
          _restoreCart(result['draft'] as Map<String, dynamic>);
        }
      });
    } catch (_) {
      // Older servers can still run plain checkout without a kitchen draft endpoint.
    }
  }

  Future<void> refreshWorkStock() async {
    if (!SystemSettingsService.visible('inventory') || !mounted) return;
    await _loadProducts();
    await _refreshKitchenDraft();
  }

  Future<void> _sendToKitchen() async {
    if (_pendingCheckout != null) {
      _notice('راجع عملية البيع المعلّقة قبل إرسال طلب جديد للمطبخ.');
      return;
    }
    if (_busy || _cart.isEmpty) return;
    final note = await showDialog<String>(
      context: context,
      builder: (_) => const _KitchenNoteDialog(),
    );
    if (!mounted || note == null || _busy) return;
    _saveDebounce?.cancel();
    setState(() => _busy = true);
    try {
      final tableId = _activeTable?['id'];
      if (tableId != null && !await _queueSave()) return;
      final request = {
        'table_id': tableId,
        'items': _cart.map((item) => item.toJson()).toList(),
        'global_discount': _globalDiscount,
        'note': note,
      };
      if (tableId == null) {
        final snapshot = jsonEncode(request);
        if (snapshot != _kitchenRequestSnapshot) {
          final random = Random.secure();
          _kitchenRequestId = List.generate(
            4,
            (_) => random.nextInt(1 << 30).toRadixString(36).padLeft(6, '0'),
          ).join();
          _kitchenRequestSnapshot = snapshot;
        }
        request['request_id'] = _kitchenRequestId;
        request['park_existing'] = _hasDirectDraft;
      }
      final result = await ApiService.businessRequest(
        '/api/kitchen/send',
        method: 'POST',
        body: request,
      );
      if (!mounted) return;
      if (tableId != null || result['parked'] == true) {
        setState(() {
          _activeTable = null;
          _hasDirectDraft = false;
          _cartNotifier.value = [];
          _cardQuantitiesNotifier.value = {};
          _globalDiscount = 0;
          _customTotalSellingPrice = null;
          _kitchenStatus = null;
          _sentToKitchen = {};
          _kitchenRequestId = null;
          _kitchenRequestSnapshot = null;
          _selectedTabIndex = 0;
        });
        if (tableId != null) await _loadTables();
      }
      _notice(
        result['added'] == 0
            ? 'الأصناف مرسلة من قبل.'
            : 'انرسل طلب ${result['id']} للمطبخ.',
      );
      await refreshWorkStock();
    } catch (error) {
      _notice('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearCart() async {
    if (_busy) return;
    if (_sentToKitchen.isNotEmpty) await _refreshKitchenDraft();
    if (!mounted) return;
    if (_sentToKitchen.isNotEmpty) {
      _notice('ألغِ الأصناف المرسلة من المطبخ قبل مسح السلة.');
      return;
    }
    if (_activeTable == null && _hasDirectDraft) {
      try {
        await ApiService.businessRequest(
          '/api/kitchen/draft',
          method: 'DELETE',
        );
      } catch (error) {
        _notice('$error');
        return;
      }
      if (!mounted) return;
      _hasDirectDraft = false;
    }
    _cartNotifier.value = [];
    _cardQuantitiesNotifier.value = {};
    _globalDiscount = 0;
    _customTotalSellingPrice = null;
    _kitchenRequestId = null;
    _kitchenRequestSnapshot = null;
    _debouncedSaveTableOrder();
  }

  String _tableFilter = 'all';

  Widget _panel(Widget child, {bool isCard = false}) => Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: isCard ? AppColors.surface : AppColors.panelSurface,
      border: Border.all(color: AppColors.border),
      borderRadius: BorderRadius.circular(18),
    ),
    child: Material(type: MaterialType.transparency, child: child),
  );

  Future<void> _selectSection(int index) async {
    FocusScope.of(context).unfocus();
    if (_busy) return;
    _kitchenQueueTimer?.cancel();
    if (index == 1 && _activeTable != null) {
      await _returnToTables();
      return;
    }
    setState(() => _selectedTabIndex = index);
    if (index == 1) await _loadTables();
    if (index == _kitchenSection) {
      _kitchenQueueTimer = Timer.periodic(const Duration(seconds: 8), (_) {
        if (_selectedTabIndex == _kitchenSection && !_busy) _loadKitchenQueue();
      });
      await _loadKitchenQueue();
    }
  }

  Future<void> _loadKitchenQueue() async {
    if (_loadingKitchenQueue || !_showKitchenQueue) return;
    setState(() => _loadingKitchenQueue = true);
    try {
      final result = await ApiService.businessRequest(
        '/api/kitchen/checkout-queue',
      );
      if (!mounted) return;
      setState(() {
        _kitchenQueue = List<Map<String, dynamic>>.from(
          result['orders'] as List,
        );
        _kitchenQueueError = null;
      });
    } catch (error) {
      if (mounted) setState(() => _kitchenQueueError = '$error');
    } finally {
      if (mounted) setState(() => _loadingKitchenQueue = false);
    }
  }

  Future<void> _finishKitchenOrder(int id, {bool dismiss = false}) async {
    if (_busy) return;
    if (!dismiss) {
      await _queueCheckout({
        'kitchen_ticket_id': id,
        'payment_method': 'نقداً',
      });
      return;
    }
    setState(() => _busy = true);
    try {
      await ApiService.businessRequest(
        '/api/kitchen/checkout-queue/$id',
        method: 'DELETE',
      );
      _notice('تم إغلاق الطلب الملغى.');
      if (!mounted) return;
      await Future.wait([_loadKitchenQueue(), _loadProducts()]);
    } catch (error) {
      _notice('$error');
      if (mounted) await _loadKitchenQueue();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _buildKitchenQueue() {
    const states = {
      'queued': 'بانتظار التحضير',
      'preparing': 'قيد التحضير',
      'ready': 'جاهز',
      'cancelled': 'ملغى',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'طلبات المطبخ (${_kitchenQueue.length})',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              IconButton(
                tooltip: 'تحديث طلبات التحضير',
                onPressed: _loadingKitchenQueue ? null : _loadKitchenQueue,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        if (_loadingKitchenQueue && _kitchenQueue.isEmpty)
          const LinearProgressIndicator(),
        if (_kitchenQueueError != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              _kitchenQueueError!,
              style: TextStyle(color: AppColors.danger),
            ),
          ),
        Expanded(
          child: _kitchenQueue.isEmpty
              ? Center(
                  child: Text(
                    _loadingKitchenQueue
                        ? 'جاري تحميل الطلبات'
                        : 'ماكو طلبات تحضير مفتوحة.',
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    for (final order in _kitchenQueue)
                      Card(
                        key: ValueKey('kitchen-order-${order['id']}'),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'طلب ${order['id']} • ${order['label']}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                '${states[order['state']] ?? ''}${order['paid'] == true ? ' • مدفوع' : ''}',
                              ),
                              const SizedBox(height: 6),
                              for (final line in order['lines'] as List)
                                Text(
                                  '${line['title']} × ${_formatQty((line['quantity'] as num).toDouble())} • ${states[line['state']] ?? ''}',
                                ),
                              for (final line in order['extras'] as List)
                                Text(
                                  '${line['title']} × ${_formatQty((line['quantity'] as num).toDouble())}',
                                ),
                              if (order['parked'] == true &&
                                  order['paid'] != true) ...[
                                if (order['payable'] == true)
                                  FilledButton.tonal(
                                    onPressed:
                                        _busy ||
                                            !appPermissions.has(
                                              'sales.create',
                                            ) ||
                                            order['state'] == 'queued'
                                        ? null
                                        : () =>
                                              _finishKitchenOrder(order['id']),
                                    child: Text(
                                      'إكمال الحساب • ${_formatQty((order['total'] as num).toDouble())} د.ع',
                                    ),
                                  ),
                                if (order['state'] == 'cancelled')
                                  TextButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _finishKitchenOrder(
                                            order['id'],
                                            dismiss: true,
                                          ),
                                    child: const Text('إغلاق الطلب الملغى'),
                                  ),
                              ],
                              if (order['table_id'] != null ||
                                  order['parked'] == false &&
                                      order['paid'] != true)
                                TextButton(
                                  onPressed: () async {
                                    if (order['table_id'] == null) {
                                      await _refreshKitchenDraft(restore: true);
                                      if (mounted) await _selectSection(0);
                                    } else {
                                      await _loadTables();
                                      if (!mounted) return;
                                      final table = _tables
                                          .where(
                                            (table) =>
                                                table['id'] ==
                                                order['table_id'],
                                          )
                                          .firstOrNull;
                                      if (table != null)
                                        await _openTable(table);
                                    }
                                  },
                                  child: Text(
                                    order['table_id'] == null
                                        ? 'فتح السلة المحفوظة'
                                        : 'فتح الطاولة',
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildTableSections() {
    if (!appPermissions.has('sales.create')) return _buildTablesGrid();
    final showGames =
        SystemSettingsService.visible('games') &&
        appPermissions.has('games.view');
    if (!showGames) return _buildTablesGrid();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('طاولات المطعم')),
              ButtonSegment(
                value: true,
                label: Text('الألعاب'),
                icon: Icon(Icons.sports_esports_outlined),
              ),
            ],
            selected: {_showTableGames},
            onSelectionChanged: (selection) {
              setState(() => _showTableGames = selection.single);
              if (!_showTableGames) unawaited(_loadTables());
            },
          ),
        ),
        Expanded(
          child: _showTableGames && _selectedTabIndex == 1
              ? TimedGamesScreen(
                  tables: _tables,
                  onOpenStationTable: appPermissions.has('tables.edit')
                      ? _openTable
                      : null,
                  onAddToSale: _activeTable == null
                      ? (session) => setState(() {
                          _directGames[session['id'] as int] = session;
                          _selectedTabIndex = 2;
                        })
                      : null,
                  onRemoveFromSale: _removeDirectGame,
                )
              : _buildTablesGrid(),
        ),
      ],
    );
  }

  Widget _buildTablesGrid() {
    final diningTables = _tables.where(
      (table) => table['game_station_id'] == null,
    );
    final occupied = diningTables.where((t) => t['is_active'] == true).length;
    final visible = diningTables
        .where(
          (t) =>
              _tableFilter == 'all' ||
              (t['is_active'] == true) == (_tableFilter == 'busy'),
        )
        .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final filter in [
                ('all', 'الكل (${diningTables.length})'),
                ('busy', 'مشغولة ($occupied)'),
                ('free', 'متاحة (${diningTables.length - occupied})'),
              ])
                ChoiceChip(
                  label: Text(filter.$2),
                  selected: _tableFilter == filter.$1,
                  onSelected: (_) => setState(() => _tableFilter = filter.$1),
                ),
              IconButton(
                tooltip: 'تحديث الطاولات',
                onPressed: _loadTables,
                icon: const Icon(Icons.refresh),
              ),
              if (appPermissions.canCreateTables)
                FilledButton.icon(
                  icon: const Icon(Icons.add),
                  label: const Text('إضافة طاولات'),
                  onPressed: () {
                    final ctrl = TextEditingController(text: '1');
                    showDialog(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        backgroundColor: AppColors.surface,
                        title: Text(
                          'إضافة طاولات جديدة',
                          style: TextStyle(color: AppColors.textPrimary),
                        ),
                        content: TextField(
                          controller: ctrl,
                          keyboardType: TextInputType.number,
                          style: TextStyle(color: AppColors.textPrimary),
                          decoration: InputDecoration(
                            labelText: 'عدد الطاولات',
                            labelStyle: TextStyle(color: AppColors.textGray),
                            filled: true,
                            fillColor: AppColors.background,
                          ),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('إلغاء'),
                          ),
                          ElevatedButton(
                            onPressed: () async {
                              final c = int.tryParse(ctrl.text) ?? 1;
                              Navigator.pop(ctx);
                              await ApiService.createTables(c);
                              _loadTables();
                            },
                            child: const Text('تأكيد'),
                          ),
                        ],
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
        Expanded(
          child: _isLoadingTables
              ? const Center(child: CircularProgressIndicator())
              : visible.isEmpty
              ? _emptyState(
                  Icons.table_restaurant_outlined,
                  'لا توجد طاولات في هذا القسم',
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final columns = (constraints.maxWidth / 210).floor().clamp(
                      1,
                      8,
                    );
                    return GridView.builder(
                      key: const PageStorageKey('pos-tables'),
                      padding: const EdgeInsets.all(12),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columns,
                        mainAxisExtent:
                            260 +
                            (MediaQuery.textScalerOf(context).scale(1) - 1)
                                    .clamp(0, 2) *
                                120,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                      ),
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final table = visible[index];
                        final active = table['is_active'] == true;
                        final color = active
                            ? AppColors.primaryLight
                            : AppColors.stockHighText;
                        return _panel(
                          InkWell(
                            key: ValueKey('table-${table['id']}'),
                            onTap: () => _openTable(table),
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      CircleAvatar(
                                        backgroundColor: color.withValues(
                                          alpha: .10,
                                        ),
                                        child: Icon(
                                          Icons.table_restaurant_outlined,
                                          color: color,
                                        ),
                                      ),
                                      const Spacer(),
                                      if (appPermissions.canDeleteTables)
                                        IconButton(
                                          tooltip: 'حذف الطاولة',
                                          icon: const Icon(
                                            Icons.delete_outline,
                                          ),
                                          color: AppColors.textSecondary,
                                          onPressed: () async {
                                            if (active) {
                                              _notice(
                                                'لا يمكن حذف طاولة مشغولة',
                                              );
                                              return;
                                            }
                                            final confirmed =
                                                await showDialog<bool>(
                                                  context: context,
                                                  builder: (ctx) => AlertDialog(
                                                    title: Text(
                                                      'حذف ${table['name']}؟',
                                                    ),
                                                    actions: [
                                                      TextButton(
                                                        onPressed: () =>
                                                            Navigator.pop(
                                                              ctx,
                                                              false,
                                                            ),
                                                        child: const Text(
                                                          'إلغاء',
                                                        ),
                                                      ),
                                                      FilledButton(
                                                        onPressed: () =>
                                                            Navigator.pop(
                                                              ctx,
                                                              true,
                                                            ),
                                                        child: const Text(
                                                          'حذف',
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                );
                                            if (confirmed != true) return;
                                            await ApiService.deleteTable(
                                              table['id'],
                                            );
                                            if (mounted) await _loadTables();
                                          },
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    table['name'] ?? '',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: AppColors.textPrimary,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 19,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    active
                                        ? 'مشغولة • طلب محفوظ'
                                        : 'متاحة لطلب جديد',
                                    style: TextStyle(
                                      color: color,
                                      fontSize: 13,
                                    ),
                                  ),
                                  const Spacer(),
                                  Text(
                                    active
                                        ? '${table['total_price'] ?? 0} د.ع'
                                        : 'ابدأ بإضافة المنتجات',
                                    style: TextStyle(
                                      color: AppColors.textSecondary,
                                      fontSize: 14,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          active
                                              ? 'فتح الطلب والحساب'
                                              : 'فتح الطاولة',
                                          style: TextStyle(
                                            color: AppColors.textPrimary,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      Icon(
                                        Icons.chevron_left,
                                        color: AppColors.primaryLight,
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                          isCard: true,
                        );
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _emptyState(IconData icon, String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 44, color: AppColors.textHint),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary),
          ),
        ],
      ),
    ),
  );

  Future<void> _loadProducts() async {
    final request = ++_productLoad;
    setState(() => _isLoading = true);
    final results = await Future.wait([
      ApiService.getProducts(
        search: _searchQuery,
        minPrice: _minPrice,
        maxPrice: _maxPrice,
        minStock: _minStock,
      ),
      ApiService.getCatalogCategories(),
    ]);
    final prods = results[0] as List<ProductModel>;
    final catalog = results[1] as List<Map<String, dynamic>>;
    final categories = <String>{
      ...catalog
          .map((row) => '${row['name'] ?? ''}'.trim())
          .where((name) => name.isNotEmpty),
      ...prods
          .map((product) => product.category.trim())
          .where((name) => name.isNotEmpty),
    }.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    if (mounted && request == _productLoad) {
      setState(() {
        _products = prods;
        _productCategories = ['الكل', ...categories];
        if (!_productCategories.contains(_selectedProductCategory)) {
          _selectedProductCategory = 'الكل';
        }
        _isLoading = false;
      });
    }
  }

  // Synchronize product card quantity with cart sidebar in real-time
  void _showVariantPickerDialog(ProductModel product) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'مجموعة ${product.name}',
          style: TextStyle(
            color: AppColors.textPrimary,
            fontSize: AppSizes.fontLarge,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: _variantGroupCards(product, (v) {
                final inCart =
                    _cart
                        .where(
                          (i) =>
                              i.product.id == product.id &&
                              i.variant?.id == v.id,
                        )
                        .firstOrNull
                        ?.quantity ??
                    0.0;
                final maxAvail = product.sharedStock
                    ? product.stockQuantity
                    : v.stockQuantity;
                final outOfStock = maxAvail <= 0;
                return Card(
                  color: AppColors.background,
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    title: Text(
                      v.name,
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    subtitle: Text(
                      'السعر: ${v.sellingPrice.toStringAsFixed(0)} د.ع'
                      '${product.sharedStock ? '  |  المتوفر (مشترك): ${_formatQty(product.stockQuantity)}' : '  |  المتوفر: ${_formatQty(v.stockQuantity)}'}'
                      '${inCart > 0 ? '  |  بالسلة: ${_formatQty(inCart)}' : ''}',
                      style: TextStyle(color: AppColors.textGray, fontSize: 12),
                    ),
                    trailing: Wrap(
                      spacing: 4,
                      children: [
                        if (!product.recipeStock &&
                            appPermissions.has('products.restock'))
                          IconButton(
                            tooltip: 'توريد ${v.name}',
                            icon: const Icon(Icons.inventory_2_outlined),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _showRestockDialog(product, selectedVariant: v);
                            },
                          ),
                        if (appPermissions.has('products.print_labels'))
                          IconButton(
                            tooltip: 'طباعة ستيكر ${v.name}',
                            icon: const Icon(Icons.print_outlined),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _showStickerPrintDialog(
                                product,
                                selectedVariant: v,
                              );
                            },
                          ),
                        FilledButton.icon(
                          onPressed: outOfStock
                              ? null
                              : () {
                                  Navigator.pop(ctx);
                                  final step = product.isWeight
                                      ? product.weightIncrementStep
                                      : 1.0;
                                  _updateProductQuantity(
                                    product,
                                    inCart + step,
                                    variant: v,
                                  );
                                },
                          icon: const Icon(Icons.add_shopping_cart, size: 16),
                          label: Text(outOfStock ? 'نفد' : 'إضافة'),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('إغلاق', style: TextStyle(color: AppColors.textGray)),
          ),
        ],
      ),
    );
  }

  List<Widget> _variantGroupCards(
    ProductModel product,
    Widget Function(ProductVariantModel) buildCard,
  ) {
    final groupedCards = <String, List<Widget>>{};
    final cards = <Widget>[];
    for (final variant in product.variants) {
      final card = buildCard(variant);
      if (variant.attributes.length < 2) {
        cards.add(card);
        continue;
      }
      final attribute = variant.attributes.entries.first;
      (groupedCards['${attribute.key}: ${attribute.value}'] ??= []).add(card);
    }
    for (final group in groupedCards.entries) {
      cards.add(
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 8),
          child: Text(
            group.key,
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
      );
      cards.addAll(group.value);
    }
    return cards;
  }

  void _updateProductQuantity(
    ProductModel product,
    double newQty, {
    ProductVariantModel? variant,
  }) {
    if (_busy || !newQty.isFinite) return;
    if (variant == null &&
        product.hasVariants &&
        product.variants.isNotEmpty &&
        newQty > 0) {
      _showVariantPickerDialog(product);
      return;
    }
    if (newQty < 0) newQty = 0.0;
    final current =
        _cart
            .where(
              (i) => i.product.id == product.id && i.variant?.id == variant?.id,
            )
            .firstOrNull
            ?.quantity ??
        0;
    final prodLatest =
        _products.where((p) => p.id == product.id).firstOrNull ?? product;
    double available;
    if (variant != null && !prodLatest.sharedStock) {
      available =
          prodLatest.variants
              .where((v) => v.id == variant.id)
              .firstOrNull
              ?.stockQuantity ??
          variant.stockQuantity;
    } else if (variant != null && prodLatest.sharedStock) {
      final otherVariantsQty = _cart
          .where(
            (i) => i.product.id == product.id && i.variant?.id != variant.id,
          )
          .fold(0.0, (s, i) => s + i.quantity);
      available = (prodLatest.stockQuantity - otherVariantsQty).clamp(
        0.0,
        prodLatest.stockQuantity,
      );
    } else {
      available = prodLatest.stockQuantity;
    }
    final sent = _sentToKitchen[(product.id, variant?.id ?? 0)] ?? 0;
    if (newQty < sent) {
      _notice('ألغِ الكمية المرسلة من المطبخ قبل حذفها من السلة.');
      return;
    }
    if (prodLatest.recipeStock) available += sent;
    if (newQty > available && newQty > current) {
      _notice(
        available <= 0
            ? 'نفد مخزون هذا المنتج.'
            : 'المتاح فقط: ${_formatQty(available)}${product.isWeight ? ' غم' : ''}',
      );
      _cardQuantitiesNotifier.value = Map.from(_cardQuantitiesNotifier.value);
      _cartNotifier.value = List.from(_cart);
      return;
    }

    final existingIndex = _cart.indexWhere(
      (item) =>
          item.product.id == product.id && item.variant?.id == variant?.id,
    );

    if (newQty > 0) {
      if (existingIndex >= 0) {
        final newCart = List<CartItemModel>.from(_cartNotifier.value);
        newCart[existingIndex].quantity = newQty;
        _cartNotifier.value = newCart;
      } else {
        _cartNotifier.value = List.from(_cartNotifier.value)
          ..add(
            CartItemModel(
              product: product,
              variant: variant,
              quantity: newQty,
              unitPurchasePrice:
                  variant?.purchasePrice ?? product.purchasePrice,
              unitSellingPrice: variant?.sellingPrice ?? product.sellingPrice,
              discount: 0.0,
            ),
          );
      }
    } else {
      if (existingIndex >= 0) {
        _cartNotifier.value = List.from(_cartNotifier.value)
          ..removeAt(existingIndex);
      }
    }

    final totalProductQtyInCart = _cartNotifier.value
        .where((item) => item.product.id == product.id)
        .fold(0.0, (s, item) => s + item.quantity);
    _cardQuantitiesNotifier.value = Map.from(_cardQuantitiesNotifier.value)
      ..[product.id] = totalProductQtyInCart;

    if (_cart.isEmpty) {
      _globalDiscount = 0.0;
    }

    // حفظ محتويات الطاولة تلقائياً بعد أي تغيير في الكمية.
    if (_activeTable != null) _debouncedSaveTableOrder();

    // Update card controller text if needed
    final key = 'card_qty_${product.id}';
    if (_controllers.containsKey(key)) {
      final ctrl = _controllers[key]!;
      String textVal = newQty == newQty.toInt()
          ? newQty.toInt().toString()
          : newQty.toString();
      if (ctrl.text != textVal) {
        ctrl.text = textVal;
      }
    }
  }

  // Method to adjust overall cart total discount directly at the sale level
  void _updateCartTotalDiscount(double newTotalDiscount) {
    if (_cart.isEmpty) return;
    final double itemDiscountSum = _cart.fold(
      0.0,
      (sum, i) => sum + i.totalDiscountAmount,
    );
    _globalDiscount = newTotalDiscount - itemDiscountSum;
  }

  // Method to adjust overall cart final price directly
  void _updateCartFinalTotal(double newFinalTotal) {
    if (_cart.isEmpty) return;
    final double baseSellingSum = _cart.fold(
      0.0,
      (sum, i) => sum + i.totalSellingAmount,
    );
    final double totalSellingSum = _customTotalSellingPrice ?? baseSellingSum;
    final double itemDiscountSum = _cart.fold(
      0.0,
      (sum, i) => sum + i.totalDiscountAmount,
    );

    double targetGlobalDiscount =
        totalSellingSum - itemDiscountSum - newFinalTotal;
    _globalDiscount = targetGlobalDiscount;
  }

  Future<String?> _askCatalogName({
    required String title,
    required String label,
  }) async {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (value) => Navigator.pop(dialogContext, value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
  }

  Future<void> _showCatalogManagementDialog() async {
    var rows = await ApiService.getCatalogCategories();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: AppColors.surface,
          title: const Text('إدارة فئات المنتجات'),
          content: SizedBox(
            width: 520,
            child: rows.isEmpty
                ? const Text('ماكو فئات إضافية حالياً.')
                : SizedBox(
                    height: 340,
                    child: ListView.builder(
                      itemCount: rows.length,
                      itemBuilder: (context, index) {
                        final row = rows[index];
                        final id = row['id'] as int;
                        final name = '${row['name']}';
                        Future<void> refreshRows() async {
                          rows = await ApiService.getCatalogCategories();
                          await _loadProducts();
                          setDialogState(() {});
                        }

                        return ListTile(
                          title: Text(name),
                          subtitle: Text('ترتيب الظهور: ${index + 1}'),
                          leading: Wrap(
                            spacing: 0,
                            children: [
                              IconButton(
                                tooltip: 'تحريك للأعلى',
                                onPressed: index == 0
                                    ? null
                                    : () async {
                                        final prior = rows[index - 1];
                                        final ok1 =
                                            await ApiService.updateCatalogCategory(
                                              id,
                                              sortOrder: index - 1,
                                            );
                                        final ok2 =
                                            ok1 &&
                                            await ApiService.updateCatalogCategory(
                                              prior['id'] as int,
                                              sortOrder: index,
                                            );
                                        if (ok2) {
                                          await refreshRows();
                                        } else {
                                          _notice('تعذر حفظ ترتيب الفئات.');
                                        }
                                      },
                                icon: const Icon(Icons.keyboard_arrow_up),
                              ),
                              IconButton(
                                tooltip: 'تحريك للأسفل',
                                onPressed: index == rows.length - 1
                                    ? null
                                    : () async {
                                        final next = rows[index + 1];
                                        final ok1 =
                                            await ApiService.updateCatalogCategory(
                                              id,
                                              sortOrder: index + 1,
                                            );
                                        final ok2 =
                                            ok1 &&
                                            await ApiService.updateCatalogCategory(
                                              next['id'] as int,
                                              sortOrder: index,
                                            );
                                        if (ok2) {
                                          await refreshRows();
                                        } else {
                                          _notice('تعذر حفظ ترتيب الفئات.');
                                        }
                                      },
                                icon: const Icon(Icons.keyboard_arrow_down),
                              ),
                            ],
                          ),
                          trailing: Wrap(
                            spacing: 0,
                            children: [
                              IconButton(
                                tooltip: 'تعديل الفئة',
                                onPressed: () async {
                                  final updated = await _askCatalogName(
                                    title: 'تعديل الفئة',
                                    label: 'اسم الفئة',
                                  );
                                  if (updated == null || updated.isEmpty)
                                    return;
                                  if (await ApiService.updateCatalogCategory(
                                    id,
                                    name: updated,
                                  )) {
                                    await refreshRows();
                                  } else {
                                    _notice(ApiService.lastError);
                                  }
                                },
                                icon: const Icon(Icons.edit_outlined),
                              ),
                              IconButton(
                                tooltip: 'حذف الفئة',
                                onPressed: () async {
                                  final confirmed = await showDialog<bool>(
                                    context: context,
                                    builder: (confirmContext) => AlertDialog(
                                      title: const Text('حذف الفئة؟'),
                                      content: Text(
                                        'حذف «$name»؟ انقل منتجاتها إلى فئة ثانية أولاً إذا كانت مستخدمة.',
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () => Navigator.pop(
                                            confirmContext,
                                            false,
                                          ),
                                          child: const Text('إلغاء'),
                                        ),
                                        FilledButton(
                                          onPressed: () => Navigator.pop(
                                            confirmContext,
                                            true,
                                          ),
                                          child: const Text('حذف'),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (confirmed != true) return;
                                  if (await ApiService.deleteCatalogCategory(
                                    id,
                                  )) {
                                    await refreshRows();
                                  } else {
                                    _notice(ApiService.lastError);
                                  }
                                },
                                icon: const Icon(Icons.delete_outline),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final name = await _askCatalogName(
                  title: 'إنشاء فئة',
                  label: 'اسم الفئة',
                );
                if (name == null || name.isEmpty) return;
                if (await ApiService.createCatalogCategory(name) != null) {
                  rows = await ApiService.getCatalogCategories();
                  await _loadProducts();
                  setDialogState(() {});
                } else {
                  _notice(ApiService.lastError);
                }
              },
              child: const Text('إنشاء فئة'),
            ),
            FilledButton.tonal(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('تم'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showAddProductDialog({String? initialBarcode}) async {
    final categoryRows = await ApiService.getCatalogCategories();
    final variantTypes = await ApiService.getVariantTypes();
    if (!mounted) return;
    final categories = <String>[
      'عام',
      ...categoryRows
          .map((row) => '${row['name']}')
          .where((name) => name != 'عام'),
    ];
    final nameCtrl = TextEditingController();
    final barcodeCtrl = TextEditingController(text: initialBarcode ?? '');
    final imageCtrl = TextEditingController();
    final descriptionCtrl = TextEditingController();
    final purchaseCtrl = TextEditingController();
    final sellingCtrl = TextEditingController();
    final stockCtrl = TextEditingController();
    final categoryCtrl = TextEditingController(text: 'عام');
    final quantity = _ProductQuantityDraft();
    final canEditRecipe =
        appPermissions.has('inventory.recipes') &&
        SystemSettingsService.visible('inventory');
    final weightUnitCtrl = TextEditingController(text: '1000');
    final weightIncCtrl = TextEditingController(text: '100');
    bool hasVariants = false;
    bool sharedStock = true;
    bool sharedPrices = true;
    bool createVariantsAsProducts = false;
    final List<VariantDraft> variantDrafts = [];
    bool creatingProduct = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            backgroundColor: AppColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            title: Row(
              children: [
                Icon(Icons.add_business, color: AppColors.primaryLight),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'إضافة منتج جديد للمخزن',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: AppSizes.fontXLarge,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    textInputAction: TextInputAction.next,
                    onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                    style: TextStyle(color: AppColors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'اسم المنتج',
                      labelStyle: TextStyle(color: AppColors.textGray),
                      filled: true,
                      fillColor: AppColors.background,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  TextField(
                    controller: descriptionCtrl,
                    maxLines: 2,
                    style: TextStyle(color: AppColors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'وصف المنتج (اختياري)',
                      labelStyle: TextStyle(color: AppColors.textGray),
                      filled: true,
                      fillColor: AppColors.background,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: barcodeCtrl,
                          textInputAction: TextInputAction.next,
                          onSubmitted: (_) =>
                              FocusScope.of(context).nextFocus(),
                          style: TextStyle(color: AppColors.textPrimary),
                          decoration: InputDecoration(
                            labelText: 'الباركود (رقم تسلسلي)',
                            labelStyle: TextStyle(color: AppColors.textGray),
                            filled: true,
                            fillColor: AppColors.background,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.border,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 14,
                          ),
                        ),
                        icon: Icon(
                          Icons.qr_code,
                          color: AppColors.primaryLight,
                          size: 18,
                        ),
                        label: const Text(
                          'توليد',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: AppSizes.fontSmall,
                          ),
                        ),
                        onPressed: () async {
                          final original = barcodeCtrl.text;
                          final barcode =
                              await ApiService.generateProductBarcode(
                                categoryCtrl.text,
                                related: variantDrafts
                                    .map(
                                      (draft) => draft.barcodeCtrl.text.trim(),
                                    )
                                    .toList(),
                              );
                          if (!context.mounted || barcodeCtrl.text != original)
                            return;
                          if (barcode == null) {
                            _notice(ApiService.lastError);
                          } else {
                            barcodeCtrl.text = barcode;
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // Image Selection (File Picker or URL)
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: imageCtrl,
                          textInputAction: TextInputAction.next,
                          onSubmitted: (_) =>
                              FocusScope.of(context).nextFocus(),
                          style: TextStyle(color: AppColors.textPrimary),
                          decoration: InputDecoration(
                            labelText: 'رابط الصورة أو مسارها',
                            hintText: 'https://... أو اختر من الجهاز',
                            hintStyle: TextStyle(
                              color: AppColors.textHint,
                              fontSize: AppSizes.fontSmall,
                            ),
                            labelStyle: TextStyle(color: AppColors.textGray),
                            filled: true,
                            fillColor: AppColors.background,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.border,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 14,
                          ),
                        ),
                        icon: Icon(
                          Icons.folder_open,
                          color: AppColors.primaryLight,
                          size: 18,
                        ),
                        label: const Text(
                          'تصفح الجهاز',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: AppSizes.fontSmall,
                          ),
                        ),
                        onPressed: () async {
                          final base64Image =
                              await FilePickerHelper.pickImageAsBase64();
                          if (base64Image != null && base64Image.isNotEmpty) {
                            setDialogState(() {
                              imageCtrl.text = base64Image;
                            });
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  if (!hasVariants || sharedPrices)
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: purchaseCtrl,
                            textInputAction: TextInputAction.next,
                            onSubmitted: (_) =>
                                FocusScope.of(context).nextFocus(),
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: AppColors.textPrimary),
                            decoration: InputDecoration(
                              labelText: 'سعر الشراء',
                              labelStyle: TextStyle(color: AppColors.textGray),
                              filled: true,
                              fillColor: AppColors.background,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: sellingCtrl,
                            textInputAction: TextInputAction.next,
                            onSubmitted: (_) =>
                                FocusScope.of(context).nextFocus(),
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: AppColors.textPrimary),
                            decoration: InputDecoration(
                              labelText: 'سعر البيع',
                              labelStyle: TextStyle(color: AppColors.textGray),
                              filled: true,
                              fillColor: AppColors.background,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: categories.contains(categoryCtrl.text)
                              ? categoryCtrl.text
                              : 'عام',
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: 'الفئة',
                            labelStyle: TextStyle(color: AppColors.textGray),
                            filled: true,
                            fillColor: AppColors.background,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          items: categories
                              .map(
                                (name) => DropdownMenuItem(
                                  value: name,
                                  child: Text(name),
                                ),
                              )
                              .toList(),
                          onChanged: (value) => setDialogState(
                            () => categoryCtrl.text = value ?? 'عام',
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'إنشاء فئة جديدة',
                        icon: Icon(
                          Icons.add_circle_outline,
                          color: AppColors.primaryLight,
                        ),
                        onPressed: () async {
                          final name = await _askCatalogName(
                            title: 'إنشاء فئة جديدة',
                            label: 'اسم الفئة',
                          );
                          if (name == null || name.trim().isEmpty) return;
                          final created =
                              await ApiService.createCatalogCategory(name);
                          if (created == null || !mounted) return;
                          setDialogState(() {
                            final value = '${created['name']}';
                            if (!categories.contains(value))
                              categories.add(value);
                            categoryCtrl.text = value;
                          });
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _productQuantityFields(
                    context,
                    quantity: quantity,
                    canEditRecipe: canEditRecipe,
                    showStock: !hasVariants || sharedStock,
                    stockCtrl: stockCtrl,
                    weightUnitCtrl: weightUnitCtrl,
                    weightIncCtrl: weightIncCtrl,
                    editing: false,
                    onChanged: (mode) =>
                        setDialogState(() => quantity.mode = mode),
                  ),
                  if (canEditRecipe && quantity.recipeStock)
                    _ProductRecipeFields(
                      quantity: quantity,
                      hasVariants: hasVariants,
                      measurements: _namedMeasurements(
                        hasVariants,
                        variantDrafts,
                      ),
                    ),
                  if (canEditRecipe)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('يحتاج تحضير بالمطبخ'),
                      value: quantity.needsPrep,
                      onChanged: (value) =>
                          setDialogState(() => quantity.needsPrep = value),
                    ),
                  const SizedBox(height: 10),
                  ProductVariantsEditor(
                    onDraftsChanged: () => setDialogState(() {}),
                    hasVariants: hasVariants,
                    recipeStock: quantity.recipeStock,
                    weighted: quantity.isWeight,
                    sharedStock: sharedStock,
                    sharedPrices: sharedPrices,
                    createAsSeparateProducts: createVariantsAsProducts,
                    allowSplitProducts: true,
                    variantTypes: variantTypes,
                    drafts: variantDrafts,
                    baseBarcodeCtrl: barcodeCtrl,
                    onGenerateBarcode: (related) =>
                        ApiService.generateProductBarcode(
                          categoryCtrl.text,
                          variant: true,
                          related: related,
                        ),
                    basePurchaseCtrl: purchaseCtrl,
                    baseSellingCtrl: sellingCtrl,
                    onHasVariantsChanged: (v) =>
                        setDialogState(() => hasVariants = v),
                    onSharedStockChanged: (v) => setDialogState(
                      () => sharedStock = createVariantsAsProducts ? false : v,
                    ),
                    onSharedPricesChanged: (v) =>
                        setDialogState(() => sharedPrices = v),
                    onCreateAsSeparateProductsChanged: (v) =>
                        setDialogState(() {
                          createVariantsAsProducts = v;
                          if (v) sharedStock = false;
                        }),
                    onSaveVariantType: (name, values) async {
                      final created = await ApiService.createVariantType(
                        name,
                        values,
                      );
                      if (created == null || !mounted) return false;
                      setDialogState(() {
                        variantTypes.removeWhere(
                          (row) => row['name'] == created['name'],
                        );
                        variantTypes.add(created);
                      });
                      return true;
                    },
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(
                  'إلغاء',
                  style: TextStyle(color: AppColors.textGray),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.button,
                  foregroundColor: AppColors.onButton,
                ),
                onPressed: creatingProduct
                    ? null
                    : () async {
                        if (nameCtrl.text.trim().isEmpty) return;
                        final measurements = _namedMeasurements(
                          hasVariants,
                          variantDrafts,
                        );
                        if (hasVariants && measurements.isEmpty) {
                          _notice('أضف قياساً واحداً على الأقل قبل الحفظ.');
                          return;
                        }
                        if (canEditRecipe && !quantity.canSave(measurements)) {
                          _notice(
                            'حدّد مواد الوصفة لكل قياس أو حصة قبل الحفظ.',
                          );
                          return;
                        }
                        final prepConfig = canEditRecipe
                            ? quantity.configForSave(measurements)
                            : null;
                        final variantsPayload = measurements
                            .map(
                              (draft) =>
                                  draft.toJson(sharedStock, sharedPrices),
                            )
                            .toList();
                        setDialogState(() => creatingProduct = true);
                        final saved = await ApiService.addProduct({
                          'name': nameCtrl.text.trim(),
                          'barcode': barcodeCtrl.text.trim(),
                          'image_url': imageCtrl.text.trim(),
                          'description': descriptionCtrl.text.trim(),
                          if (!hasVariants || sharedPrices) ...{
                            'purchase_price':
                                double.tryParse(purchaseCtrl.text) ?? 0.0,
                            'selling_price':
                                double.tryParse(sellingCtrl.text) ?? 0.0,
                          },
                          if (!quantity.recipeStock &&
                              (!hasVariants || sharedStock))
                            'stock_quantity':
                                double.tryParse(stockCtrl.text) ?? 0,
                          'category': categoryCtrl.text.trim(),
                          'is_weight': quantity.isWeight,
                          'weight_unit_grams':
                              int.tryParse(weightUnitCtrl.text) ?? 1000,
                          'weight_increment_step':
                              double.tryParse(weightIncCtrl.text) ?? 100.0,
                          'has_variants': hasVariants,
                          'shared_stock': sharedStock,
                          'shared_prices': sharedPrices,
                          'create_variants_as_products':
                              createVariantsAsProducts,
                          'variants': variantsPayload,
                          if (prepConfig != null) 'prep_config': prepConfig,
                        });
                        if (!ctx.mounted) return;
                        if (!saved) {
                          setDialogState(() => creatingProduct = false);
                          _notice(ApiService.lastError);
                          return;
                        }
                        Navigator.pop(ctx);
                        if (mounted) _loadProducts();
                      },
                child: const Text(
                  'إضافة المنتج',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _editExistingRecipe(ProductModel product) async {
    try {
      final saved = await editProductRecipe(
        context,
        productId: product.id,
        weighted: product.isWeight,
        portions: product.variants.isEmpty
            ? {'0': 'الحصة الواحدة'}
            : {
                for (final variant in product.variants)
                  '${variant.id}': variant.name,
              },
      );
      if (saved != null && mounted) await _loadProducts();
    } catch (error) {
      _notice('$error');
    }
  }

  Future<void> _showEditProductDialog(ProductModel product) async {
    final categoryRows = await ApiService.getCatalogCategories();
    final variantTypes = await ApiService.getVariantTypes();
    if (!mounted) return;
    final categories = <String>[
      'عام',
      ...categoryRows
          .map((row) => '${row['name']}')
          .where((name) => name != 'عام'),
    ];
    if (product.category.trim().isNotEmpty &&
        !categories.contains(product.category)) {
      categories.add(product.category);
    }
    final nameCtrl = TextEditingController(text: product.name);
    final barcodeCtrl = TextEditingController(text: product.barcode);
    final imageCtrl = TextEditingController(text: product.imageUrl);
    final descriptionCtrl = TextEditingController(text: product.description);
    final purchaseCtrl = TextEditingController(
      text: product.purchasePrice.toString(),
    );
    final sellingCtrl = TextEditingController(
      text: product.sellingPrice.toString(),
    );
    final stockCtrl = TextEditingController(
      text: '${product.physicalStockQuantity ?? product.stockQuantity}',
    );
    final categoryCtrl = TextEditingController(text: product.category);
    final quantity = _ProductQuantityDraft(product: product);
    final canEditRecipe =
        appPermissions.has('inventory.recipes') &&
        SystemSettingsService.visible('inventory');
    final weightUnitCtrl = TextEditingController(
      text: '${product.weightUnitGrams}',
    );
    final weightIncCtrl = TextEditingController(
      text: '${product.weightIncrementStep}',
    );
    bool hasVariants = product.hasVariants;
    bool sharedStock =
        !product.hasVariants ||
        (product.physicalSharedStock ?? product.sharedStock);
    bool sharedPrices = !product.hasVariants || product.sharedPrices;
    final List<VariantDraft> variantDrafts = product.variants
        .map(
          (v) => VariantDraft(
            id: v.id,
            name: v.name,
            barcode: v.barcode,
            purchasePrice: v.purchasePrice,
            sellingPrice: v.sellingPrice,
            stockQuantity: v.physicalStockQuantity ?? v.stockQuantity,
            imageUrl: v.customImageUrl,
            description: v.customDescription,
            attributes: v.attributes,
          ),
        )
        .toList();

    bool savingProduct = false;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            backgroundColor: AppColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            title: Row(
              children: [
                Icon(Icons.edit, color: AppColors.primaryLight),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'تعديل بيانات المنتج: ${product.name}',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: AppSizes.fontXLarge,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (appPermissions.has('menu.manage'))
                    MenuVisibilityTile(productId: product.id),
                  TextField(
                    controller: nameCtrl,
                    textInputAction: TextInputAction.next,
                    onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                    style: TextStyle(color: AppColors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'اسم المنتج',
                      labelStyle: TextStyle(color: AppColors.textGray),
                      filled: true,
                      fillColor: AppColors.background,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  TextField(
                    controller: descriptionCtrl,
                    maxLines: 2,
                    style: TextStyle(color: AppColors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'وصف المنتج (اختياري)',
                      labelStyle: TextStyle(color: AppColors.textGray),
                      filled: true,
                      fillColor: AppColors.background,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: barcodeCtrl,
                          textInputAction: TextInputAction.next,
                          onSubmitted: (_) =>
                              FocusScope.of(context).nextFocus(),
                          style: TextStyle(color: AppColors.textPrimary),
                          decoration: InputDecoration(
                            labelText: 'الباركود (رقم تسلسلي)',
                            labelStyle: TextStyle(color: AppColors.textGray),
                            filled: true,
                            fillColor: AppColors.background,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.border,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 14,
                          ),
                        ),
                        icon: Icon(
                          Icons.qr_code,
                          color: AppColors.primaryLight,
                          size: 18,
                        ),
                        label: const Text(
                          'توليد',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: AppSizes.fontSmall,
                          ),
                        ),
                        onPressed: () async {
                          final original = barcodeCtrl.text;
                          final barcode =
                              await ApiService.generateProductBarcode(
                                categoryCtrl.text,
                                related: variantDrafts
                                    .map(
                                      (draft) => draft.barcodeCtrl.text.trim(),
                                    )
                                    .toList(),
                                productId: product.id,
                              );
                          if (!context.mounted || barcodeCtrl.text != original)
                            return;
                          if (barcode == null) {
                            _notice(ApiService.lastError);
                          } else {
                            barcodeCtrl.text = barcode;
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: imageCtrl,
                          textInputAction: TextInputAction.next,
                          onSubmitted: (_) =>
                              FocusScope.of(context).nextFocus(),
                          style: TextStyle(color: AppColors.textPrimary),
                          decoration: InputDecoration(
                            labelText: 'رابط الصورة أو مسارها',
                            labelStyle: TextStyle(color: AppColors.textGray),
                            filled: true,
                            fillColor: AppColors.background,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.border,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 14,
                          ),
                        ),
                        icon: Icon(
                          Icons.folder_open,
                          color: AppColors.primaryLight,
                          size: 18,
                        ),
                        label: const Text(
                          'تصفح الجهاز',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: AppSizes.fontSmall,
                          ),
                        ),
                        onPressed: () async {
                          final base64Image =
                              await FilePickerHelper.pickImageAsBase64();
                          if (base64Image != null && base64Image.isNotEmpty) {
                            setDialogState(() {
                              imageCtrl.text = base64Image;
                            });
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  if (!hasVariants || sharedPrices)
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: purchaseCtrl,
                            textInputAction: TextInputAction.next,
                            onSubmitted: (_) =>
                                FocusScope.of(context).nextFocus(),
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: AppColors.textPrimary),
                            decoration: InputDecoration(
                              labelText: 'سعر الشراء',
                              labelStyle: TextStyle(color: AppColors.textGray),
                              filled: true,
                              fillColor: AppColors.background,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: sellingCtrl,
                            textInputAction: TextInputAction.next,
                            onSubmitted: (_) =>
                                FocusScope.of(context).nextFocus(),
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: AppColors.textPrimary),
                            decoration: InputDecoration(
                              labelText: 'سعر البيع',
                              labelStyle: TextStyle(color: AppColors.textGray),
                              filled: true,
                              fillColor: AppColors.background,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: categories.contains(categoryCtrl.text)
                              ? categoryCtrl.text
                              : 'عام',
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: 'الفئة',
                            labelStyle: TextStyle(color: AppColors.textGray),
                            filled: true,
                            fillColor: AppColors.background,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          items: categories
                              .map(
                                (name) => DropdownMenuItem(
                                  value: name,
                                  child: Text(name),
                                ),
                              )
                              .toList(),
                          onChanged: (value) => setDialogState(
                            () => categoryCtrl.text = value ?? 'عام',
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'إنشاء فئة جديدة',
                        icon: Icon(
                          Icons.add_circle_outline,
                          color: AppColors.primaryLight,
                        ),
                        onPressed: () async {
                          final name = await _askCatalogName(
                            title: 'إنشاء فئة جديدة',
                            label: 'اسم الفئة',
                          );
                          if (name == null || name.trim().isEmpty) return;
                          final created =
                              await ApiService.createCatalogCategory(name);
                          if (created == null || !mounted) return;
                          setDialogState(() {
                            final value = '${created['name']}';
                            if (!categories.contains(value))
                              categories.add(value);
                            categoryCtrl.text = value;
                          });
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _productQuantityFields(
                    context,
                    quantity: quantity,
                    canEditRecipe: canEditRecipe,
                    showStock: !hasVariants || sharedStock,
                    stockCtrl: stockCtrl,
                    weightUnitCtrl: weightUnitCtrl,
                    weightIncCtrl: weightIncCtrl,
                    editing: true,
                    onChanged: (mode) =>
                        setDialogState(() => quantity.mode = mode),
                  ),
                  if (canEditRecipe && quantity.recipeStock)
                    _ProductRecipeFields(
                      quantity: quantity,
                      hasVariants: hasVariants,
                      measurements: _namedMeasurements(
                        hasVariants,
                        variantDrafts,
                      ),
                    ),
                  if (canEditRecipe)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('يحتاج تحضير بالمطبخ'),
                      value: quantity.needsPrep,
                      onChanged: (value) =>
                          setDialogState(() => quantity.needsPrep = value),
                    ),
                  const SizedBox(height: 10),
                  ProductVariantsEditor(
                    onDraftsChanged: () => setDialogState(() {}),
                    hasVariants: hasVariants,
                    recipeStock: quantity.recipeStock,
                    weighted: quantity.isWeight,
                    sharedStock: sharedStock,
                    sharedPrices: sharedPrices,
                    variantTypes: variantTypes,
                    drafts: variantDrafts,
                    baseBarcodeCtrl: barcodeCtrl,
                    onGenerateBarcode: (related) =>
                        ApiService.generateProductBarcode(
                          categoryCtrl.text,
                          variant: true,
                          related: related,
                        ),
                    basePurchaseCtrl: purchaseCtrl,
                    baseSellingCtrl: sellingCtrl,
                    onHasVariantsChanged: (v) =>
                        setDialogState(() => hasVariants = v),
                    onSharedStockChanged: (v) =>
                        setDialogState(() => sharedStock = v),
                    onSharedPricesChanged: (v) =>
                        setDialogState(() => sharedPrices = v),
                    onSaveVariantType: (name, values) async {
                      final created = await ApiService.createVariantType(
                        name,
                        values,
                      );
                      if (created == null || !mounted) return false;
                      setDialogState(() {
                        variantTypes.removeWhere(
                          (row) => row['name'] == created['name'],
                        );
                        variantTypes.add(created);
                      });
                      return true;
                    },
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(
                  'إلغاء',
                  style: TextStyle(color: AppColors.textGray),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.button,
                  foregroundColor: AppColors.onButton,
                ),
                onPressed: savingProduct
                    ? null
                    : () async {
                        if (nameCtrl.text.trim().isEmpty) return;
                        final measurements = _namedMeasurements(
                          hasVariants,
                          variantDrafts,
                        );
                        if (hasVariants && measurements.isEmpty) {
                          _notice('أضف قياساً واحداً على الأقل قبل الحفظ.');
                          return;
                        }
                        if (canEditRecipe && !quantity.canSave(measurements)) {
                          _notice(
                            'حدّد مواد الوصفة لكل قياس أو حصة قبل الحفظ.',
                          );
                          return;
                        }
                        final prepConfig = canEditRecipe
                            ? quantity.configForSave(measurements)
                            : null;
                        final variantsPayload = measurements
                            .map(
                              (draft) =>
                                  draft.toJson(sharedStock, sharedPrices),
                            )
                            .toList();
                        setDialogState(() => savingProduct = true);
                        final ok = await ApiService.updateProduct(product.id, {
                          'name': nameCtrl.text.trim(),
                          'barcode': barcodeCtrl.text.trim(),
                          'image_url': imageCtrl.text.trim(),
                          'description': descriptionCtrl.text.trim(),
                          if (!hasVariants || sharedPrices) ...{
                            'purchase_price':
                                double.tryParse(purchaseCtrl.text) ?? 0.0,
                            'selling_price':
                                double.tryParse(sellingCtrl.text) ?? 0.0,
                          },
                          if (!quantity.recipeStock &&
                              (!hasVariants || sharedStock))
                            'stock_quantity':
                                double.tryParse(stockCtrl.text) ?? 0,
                          'category': categoryCtrl.text.trim(),
                          'is_weight': quantity.isWeight,
                          'weight_unit_grams':
                              int.tryParse(weightUnitCtrl.text) ?? 1000,
                          'weight_increment_step':
                              double.tryParse(weightIncCtrl.text) ?? 100.0,
                          'has_variants': hasVariants,
                          'shared_stock': sharedStock,
                          'shared_prices': sharedPrices,
                          'variants': variantsPayload,
                          if (prepConfig != null) 'prep_config': prepConfig,
                        });
                        if (!mounted || !ctx.mounted) return;
                        if (!ok) {
                          setDialogState(() => savingProduct = false);
                          _notice(ApiService.lastError);
                          return;
                        }
                        Navigator.pop(ctx);
                        _loadProducts();
                      },
                child: const Text(
                  'حفظ التعديلات',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showRestockDialog(
    ProductModel product, {
    ProductVariantModel? selectedVariant,
  }) async {
    final variant =
        selectedVariant ??
        await _pickVariant(product, 'اختر القياس المراد توريده');
    if (!mounted ||
        (product.hasVariants && product.variants.isNotEmpty && variant == null))
      return;
    final label = variant == null
        ? product.name
        : '${product.name} - ${variant.name}';
    final purchasePrice = !product.sharedPrices && variant != null
        ? variant.purchasePrice
        : product.purchasePrice;
    final sellingPrice = !product.sharedPrices && variant != null
        ? variant.sellingPrice
        : product.sellingPrice;
    final qtyCtrl = TextEditingController(text: '10');
    final purchasePriceCtrl = TextEditingController(
      text: _formatQty(purchasePrice),
    );
    final sellingPriceCtrl = TextEditingController(
      text: _formatQty(sellingPrice),
    );

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppColors.primaryLight.withOpacity(0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                Icons.add_business_outlined,
                color: AppColors.primaryLight,
                size: 22,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'توريد وشراء شحنة إضافية: $label',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: AppSizes.fontHeader,
                  fontWeight: FontWeight.bold,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: qtyCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                style: TextStyle(color: AppColors.textPrimary),
                decoration: InputDecoration(
                  labelText: 'الكمية المضافة للمخزن',
                  labelStyle: TextStyle(color: AppColors.textGray),
                  prefixIcon: Icon(
                    Icons.inventory_2_outlined,
                    color: AppColors.primaryLight,
                    size: 20,
                  ),
                  filled: true,
                  fillColor: AppColors.background,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: purchasePriceCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                style: TextStyle(color: AppColors.textPrimary),
                decoration: InputDecoration(
                  labelText: 'سعر الشراء للشحنة (تكلفة القطعة)',
                  labelStyle: TextStyle(color: AppColors.textGray),
                  prefixIcon: const Icon(
                    Icons.shopping_cart_checkout,
                    color: AppColors.warning,
                    size: 20,
                  ),
                  helperText:
                      'سعر الشراء الحالي: ${_formatQty(purchasePrice)} د.ع',
                  helperStyle: TextStyle(
                    color: AppColors.textGray,
                    fontSize: 11,
                  ),
                  filled: true,
                  fillColor: AppColors.background,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: sellingPriceCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                style: TextStyle(color: AppColors.textPrimary),
                decoration: InputDecoration(
                  labelText: 'سعر البيع للزبون (تحديث السعر)',
                  labelStyle: TextStyle(color: AppColors.textGray),
                  prefixIcon: const Icon(
                    Icons.sell_outlined,
                    color: AppColors.success,
                    size: 20,
                  ),
                  helperText:
                      'سعر البيع الحالي: ${_formatQty(sellingPrice)} د.ع (يمكن تعديله)',
                  helperStyle: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 11,
                  ),
                  filled: true,
                  fillColor: AppColors.background,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              _showEditProductDialog(product);
            },
            icon: const Icon(Icons.tune),
            label: const Text('تعديل كامل للمنتج'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('إلغاء', style: TextStyle(color: AppColors.textGray)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.success,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
            onPressed: () async {
              final qty = double.tryParse(qtyCtrl.text) ?? 0;
              final pPrice =
                  double.tryParse(purchasePriceCtrl.text) ?? purchasePrice;
              final sPrice =
                  double.tryParse(sellingPriceCtrl.text) ?? sellingPrice;
              if (qty.isFinite && qty > 0) {
                Navigator.pop(ctx);
                final ok = await ApiService.restockProduct(
                  product.id,
                  qty,
                  pPrice,
                  sellingPrice: sPrice,
                  variantId: variant?.id,
                );
                if (!mounted) return;
                _notice(ok ? 'تم توريد $label' : ApiService.lastError);
                _loadProducts();
                if (ok && appPermissions.has('products.print_labels')) {
                  await _showStickerPrintDialog(
                    product,
                    selectedVariant: variant,
                    initialCopies: qty.ceil(),
                  );
                }
              } else {
                _notice('أدخل كمية توريد أكبر من صفر.');
              }
            },
            child: const Text(
              'تأكيد التوريد والأسعار',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<ProductVariantModel?> _pickVariant(
    ProductModel product,
    String title,
  ) async {
    if (!product.hasVariants || product.variants.isEmpty) return null;
    return showDialog<ProductVariantModel>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(title),
        children: [
          for (final variant in product.variants)
            if (variant.id != null)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(dialogContext, variant),
                child: ListTile(
                  title: Text(variant.name),
                  subtitle: variant.barcode.isEmpty
                      ? null
                      : Text(variant.barcode),
                ),
              ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('إلغاء'),
          ),
        ],
      ),
    );
  }

  Future<void> _showStickerPrintDialog(
    ProductModel product, {
    ProductVariantModel? selectedVariant,
    int initialCopies = 1,
  }) async {
    final variant =
        selectedVariant ??
        await _pickVariant(product, 'اختر القياس لطباعة الستيكر');
    if (!mounted ||
        (product.hasVariants && product.variants.isNotEmpty && variant == null))
      return;
    final variantId = variant?.id;
    final printerData = await ApiService.getLabelPrinters();
    final previewData = await ApiService.getStickerPreview(
      product.id,
      variantId: variantId,
    );
    if (!mounted) return;
    if (previewData['status'] != 'success') {
      _notice(previewData['message']?.toString() ?? 'تعذّر عرض الستيكر.');
      return;
    }

    final printers = List<String>.from(printerData['printers'] ?? const []);
    final preferred = printerData['default_printer']?.toString();
    String? selectedPrinter = printers.contains(preferred)
        ? preferred
        : (printers.isNotEmpty ? printers.first : null);
    const maxCopies = 1000;
    final copiesCtrl = TextEditingController(text: '$initialCopies');
    final previewUrl = previewData['preview']?.toString() ?? '';
    Uint8List? previewBytes;
    if (previewUrl.startsWith('data:image')) {
      try {
        previewBytes = base64Decode(previewUrl.split(',').last);
      } catch (_) {}
    }

    showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: AppColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: Row(
            children: [
              Icon(Icons.local_offer_outlined, color: AppColors.primaryLight),
              const SizedBox(width: 8),
              const Expanded(child: Text('طباعة ستيكرات الباركود')),
            ],
          ),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (previewBytes != null)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.memory(previewBytes!, fit: BoxFit.contain),
                    ),
                  const SizedBox(height: 12),
                  Text(
                    '${previewData['label_name'] ?? product.name}\nالباركود: ${previewData['barcode']}',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: selectedPrinter,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'طابعة الستيكرات',
                      border: OutlineInputBorder(),
                    ),
                    items: printers
                        .map(
                          (printer) => DropdownMenuItem(
                            value: printer,
                            child: Text(
                              printer,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: printers.isEmpty
                        ? null
                        : (value) =>
                              setDialogState(() => selectedPrinter = value),
                  ),
                  if (printers.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        'لا توجد طابعة ويندوز متصلة حالياً. ثبّت تعريف الطابعة ثم أعد فتح النافذة.',
                        style: TextStyle(
                          color: AppColors.warning,
                          fontSize: 12,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: copiesCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: 'عدد الستيكرات',
                      helperText: initialCopies > maxCopies
                          ? 'يمكن طباعة $maxCopies ستيكر في كل دفعة.'
                          : null,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('إلغاء'),
            ),
            FilledButton.icon(
              onPressed: selectedPrinter == null
                  ? null
                  : () async {
                      final copies = int.tryParse(copiesCtrl.text) ?? 0;
                      if (copies < 1 || copies > maxCopies) {
                        _notice('أدخل عدد ستيكرات من 1 إلى $maxCopies.');
                        return;
                      }
                      final ok = await ApiService.printProductStickers(
                        product.id,
                        printerName: selectedPrinter!,
                        copies: copies,
                        variantId: variantId,
                      );
                      if (!context.mounted) return;
                      if (ok) {
                        Navigator.pop(dialogContext);
                        _notice('تم إرسال الستيكرات إلى الطابعة.');
                        _loadProducts();
                      } else {
                        _notice(ApiService.lastError);
                      }
                    },
              icon: const Icon(Icons.print_outlined),
              label: const Text('طباعة الآن'),
            ),
          ],
        ),
      ),
    );
  }

  void _showRestockHistoryDialog(ProductModel product) async {
    final history = await ApiService.getRestockHistory(product.id);
    if (!mounted) return;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppColors.primaryLight.withOpacity(0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                Icons.history,
                color: AppColors.primaryLight,
                size: 22,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'سجل مشتريات: ${product.name}',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: AppSizes.fontHeader,
                  fontWeight: FontWeight.bold,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 500,
          height: 380,
          child: history.isEmpty
              ? Center(
                  child: Text(
                    'لا توجد سجلات شراء سابقة',
                    style: TextStyle(color: AppColors.textGray),
                  ),
                )
              : ListView.builder(
                  itemCount: history.length,
                  itemBuilder: (context, index) {
                    final h = history[index];
                    final isInitial =
                        h.note.contains('أول') || index == history.length - 1;
                    final qtyStr = (h.quantity % 1 == 0)
                        ? h.quantity.toInt().toString()
                        : h.quantity.toString();
                    final labelText = isInitial
                        ? 'أول عملية شراء (إضافة المنتج)'
                        : (h.note.isNotEmpty ? h.note : 'توريد شحنة إضافية');

                    return Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.background,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isInitial
                              ? AppColors.success.withOpacity(0.4)
                              : AppColors.border,
                          width: 1,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: isInitial
                                      ? AppColors.stockHighBg
                                      : AppColors.primaryLight.withOpacity(
                                          0.15,
                                        ),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      isInitial
                                          ? Icons.star
                                          : Icons.inventory_2_outlined,
                                      size: 13,
                                      color: isInitial
                                          ? AppColors.stockHighText
                                          : AppColors.primaryLight,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      labelText,
                                      style: TextStyle(
                                        color: isInitial
                                            ? AppColors.stockHighText
                                            : AppColors.primaryLight,
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Text(
                                '${h.purchasePrice.toStringAsFixed(0)} د.ع',
                                style: const TextStyle(
                                  color: AppColors.success,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.shopping_bag_outlined,
                                    size: 15,
                                    color: AppColors.textGray,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    'الكمية: $qtyStr',
                                    style: TextStyle(
                                      color: AppColors.textPrimary,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                              Row(
                                children: [
                                  Icon(
                                    Icons.access_time,
                                    size: 14,
                                    color: AppColors.textGray,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    h.createdAt,
                                    style: TextStyle(
                                      color: AppColors.textGray,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('إغلاق', style: TextStyle(color: AppColors.textGray)),
          ),
        ],
      ),
    );
  }

  void _confirmDeleteProduct(ProductModel product) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text(
          'تأكيد حذف المنتج',
          style: TextStyle(color: AppColors.textPrimary),
        ),
        content: Text(
          'هل أنت متأكد من حذف ${product.name}؟',
          style: TextStyle(color: AppColors.textDialog),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () async {
              Navigator.pop(ctx);
              await ApiService.deleteProduct(product.id);
              _loadProducts();
            },
            child: const Text('حذف', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  void _initializeCheckout() {
    final scope = ApiService.checkoutScope;
    if (scope == null || !appPermissions.has('sales.create')) return;
    try {
      _pendingCheckout = PendingCheckout.firstFor(scope);
      _scheduleCheckoutRetry();
      unawaited(_submitPendingCheckout());
    } catch (_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _notice('تعذرت قراءة طلبات البيع المحفوظة على هذا الجهاز.');
      });
    }
    unawaited(_loadOfflineSalesPreference());
    unawaited(_warmCheckoutTarget(scope));
  }

  Future<void> _loadOfflineSalesPreference() async {
    try {
      final data = await ApiService.businessRequest('/api/cashier-link');
      if (mounted) {
        setState(() => _offlineSalesAllowed = data['offline_sales'] == true);
      }
    } catch (_) {
      _offlineSalesAllowed = false;
    }
  }

  Future<void> _warmCheckoutTarget(String scope) async {
    try {
      await _identifyCheckoutTarget(scope);
    } catch (_) {
      // A verified target from an earlier session can still be used offline.
    }
  }

  Future<String> _identifyCheckoutTarget(String scope) {
    return _checkoutTarget ??= ApiService.getCheckoutTarget()
        .then((target) {
          if (ApiService.checkoutScope == scope) {
            PendingCheckout.cacheTarget(scope, target);
          }
          return target;
        })
        .whenComplete(() => _checkoutTarget = null);
  }

  void _scheduleCheckoutRetry() {
    _checkoutTimer?.cancel();
    if (_pendingCheckout == null || _pendingCheckout!.review != null) return;
    _checkoutTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      unawaited(_submitPendingCheckout());
    });
  }

  Future<void> _completeCheckout() async {
    if (_cart.isEmpty && _saleGames.isEmpty) return;
    if (_saleGames.any(
      (session) => session['running'] == true || session['paused'] == true,
    )) {
      _notice('أنه جلسات اللعب قبل تسديد الحساب.');
      return;
    }
    await _queueCheckout({
      'payment_method': 'نقداً',
      'global_discount': _globalDiscount,
      'table_id': _activeTable?['id'],
      'items': _cart.map((item) => item.toJson()).toList(),
      if (_saleGames.isNotEmpty)
        'game_session_ids': _saleGames.map((session) => session['id']).toList(),
      if (_saleGames.isNotEmpty)
        'game_session_minutes': {
          for (final session in _saleGames)
            '${session['id']}': session['minutes'],
        },
    });
  }

  Future<void> _queueCheckout(Map<String, dynamic> body) async {
    final scope = ApiService.checkoutScope;
    if (_busy || scope == null) return;
    setState(() => _busy = true);
    try {
      final previous = PendingCheckout.firstFor(scope);
      if (previous != null && !_offlineSalesAllowed) {
        setState(() => _pendingCheckout = previous);
        _scheduleCheckoutRetry();
        _notice('راجع عملية البيع المعلّقة قبل إكمال حساب جديد.');
        return;
      }
      var target = PendingCheckout.cachedTarget(scope);
      if (target == null) {
        try {
          target = await _identifyCheckoutTarget(scope);
        } catch (_) {
          if (!_offlineSalesAllowed) {
            _notice(
              'اتصل بالكاشير الرئيسي أولاً حتى يقدر الجهاز يحفظ الطلبات عند الانقطاع.',
            );
            return;
          }
        }
      }
      if (!mounted || ApiService.checkoutScope != scope) return;
      if (body['table_id'] != null) {
        _saveDebounce?.cancel();
        // Only wait for writes already sent. A new save after a confirmed
        // checkout could recreate a table order after a lost reply.
        await _saveTail;
        if (!mounted || ApiService.checkoutScope != scope) return;
        if (_tableRevision == null) {
          _notice(
            'تعذر تحديد نسخة طلب الطاولة. حدّث الاتصال ثم أعد فتح الطاولة.',
          );
          return;
        }
        body['table_revision'] = _tableRevision;
      }
      final pending = PendingCheckout.create(scope, {
        ...body,
        if (target != null) 'checkout_target': target,
      });
      pending.save();
      setState(() {
        _pendingCheckout = PendingCheckout.firstFor(scope);
        _checkoutMessage = null;
        if (body['kitchen_ticket_id'] == null) {
          _sentToKitchen = {};
          _kitchenStatus = null;
          _hasDirectDraft = false;
          _activeTable = null;
          _tableGames = [];
          _directGames.clear();
          _tableRevision = null;
          _cartNotifier.value = [];
          _cardQuantitiesNotifier.value = {};
          _globalDiscount = 0.0;
          _customTotalSellingPrice = null;
        }
      });
      _scheduleCheckoutRetry();
    } catch (_) {
      _notice('تعذر حفظ طلب البيع على الجهاز. بقي الطلب في مكانه.');
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted) await _submitPendingCheckout();
  }

  Future<void> _refreshTableGames() async {
    final tableId = _activeTable?['id'] as int?;
    if (tableId == null) return;
    final order = await ApiService.getTableOrder(tableId);
    if (!mounted || _activeTable?['id'] != tableId) return;
    if (order == null) {
      _notice(ApiService.lastError);
      return;
    }
    setState(() {
      _tableGames = List<Map<String, dynamic>>.from(
        order['game_sessions'] as List? ?? [],
      );
    });
  }

  void _removeDirectGame(int id) {
    setState(() => _directGames.remove(id));
  }

  Future<void> _changeCartGame(
    Map<String, dynamic> session, {
    required bool remove,
  }) async {
    final id = session['id'] as int;
    final tableId = _activeTable?['id'];
    int? minutes;
    if (remove) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('إلغاء جلسة ${session['name']}؟'),
          content: const Text('تنشال الجلسة ومبلغها من الحساب.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('رجوع'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('إلغاء الجلسة'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    } else {
      minutes = await showDialog<int>(
        context: context,
        builder: (_) => GameDurationDialog(
          stationName: session['name'] as String,
          initialMinutes: session['minutes'] as int,
        ),
      );
      if (minutes == null) return;
    }
    if (!mounted || _busy || tableId != _activeTable?['id']) return;
    setState(() => _busy = true);
    try {
      final response = await ApiService.businessRequest(
        '/api/sales/games/sessions/$id/${remove ? 'cancel' : 'edit'}',
        method: 'POST',
        body: minutes == null ? null : {'duration_minutes': minutes},
      );
      if (!mounted) return;
      if (tableId != null) {
        await _refreshTableGames();
      } else if (remove) {
        _removeDirectGame(id);
      } else {
        setState(
          () => _directGames[id] = response['session'] as Map<String, dynamic>,
        );
      }
    } catch (error) {
      _notice(error.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showGamePicker() async {
    final table = _activeTable;
    if (_busy) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: Dialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 20,
          ),
          child: SizedBox(
            width: 760,
            height: 520,
            child: Column(
              children: [
                ListTile(
                  title: Text('ألعاب • ${table?['name'] ?? 'بيع مباشر'}'),
                  trailing: IconButton(
                    tooltip: 'إغلاق',
                    onPressed: () => Navigator.pop(dialogContext),
                    icon: const Icon(Icons.close),
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: TimedGamesScreen(
                    tables: _tables,
                    tableId: table?['id'] as int?,
                    stationId: table?['game_station_id'] as int?,
                    forDirectSale: table == null,
                    onTableChanged: table == null ? null : _refreshTableGames,
                    onAddToSale: table == null
                        ? (session) => setState(() {
                            _directGames[session['id'] as int] = session;
                          })
                        : null,
                    onRemoveFromSale: _removeDirectGame,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (mounted && table != null && _activeTable?['id'] == table['id']) {
      await _refreshTableGames();
    }
  }

  Future<void> _submitPendingCheckout({bool manual = false}) async {
    var pending = _pendingCheckout;
    if (pending == null ||
        _sendingCheckout ||
        pending.scope != ApiService.checkoutScope ||
        (!manual && pending.review != null))
      return;
    if (pending.review != null) {
      final retry = PendingCheckout(pending.key, pending.scope, pending.body);
      try {
        retry.save();
      } catch (_) {
        _notice('تعذر تحديث الطلب المحفوظ على هذا الجهاز.');
        return;
      }
      pending = retry;
      _pendingCheckout = retry;
      _scheduleCheckoutRetry();
    }
    if (!pending.body.containsKey('checkout_target')) {
      try {
        final target = await _identifyCheckoutTarget(pending.scope);
        final ready = PendingCheckout(pending.key, pending.scope, {
          ...pending.body,
          'checkout_target': target,
        });
        ready.save();
        pending = ready;
        _pendingCheckout = ready;
      } catch (_) {
        if (mounted) {
          setState(() => _checkoutMessage =
              'البيع محفوظ على هذا الجهاز؛ ينتظر رجوع اتصال الرئيسي للمزامنة.');
        }
        return;
      }
    }
    final checkout = pending;
    setState(() => _sendingCheckout = true);
    try {
      final result = await ApiService.submitCheckout(checkout.body);
      if (result.confirmed) {
        checkout.remove();
        if (!mounted || checkout.scope != ApiService.checkoutScope) return;
        setState(() {
          _pendingCheckout = PendingCheckout.firstFor(checkout.scope);
          _checkoutMessage = null;
          _lastReceipt = result.sale;
          _lastReceiptScope = checkout.scope;
        });
        _scheduleCheckoutRetry();
        _notice('تم إكمال البيع وتحديث المخزون بنجاح');
        if (result.sale case final sale?) {
          unawaited(
            showDialog<void>(
              context: context,
              builder: (_) =>
                  SaleReceiptDialog(sale: sale, afterCheckout: true),
            ),
          );
        }
        await Future.wait([
          _loadProducts(),
          _loadTables(),
          if (_showKitchenQueue) _loadKitchenQueue(),
        ]);
      } else if (result.review) {
        final review = checkout.forReview(result.message);
        review.save();
        if (!mounted) return;
        setState(() {
          _pendingCheckout = review;
          _checkoutMessage = null;
        });
        _scheduleCheckoutRetry();
      } else if (mounted) {
        setState(() => _checkoutMessage = result.message);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _checkoutMessage =
              'تعذر الحصول على تأكيد السيرفر. ستتم إعادة المحاولة.',
        );
      }
    } finally {
      if (mounted) setState(() => _sendingCheckout = false);
    }
  }

  Future<void> _removeRejectedCheckout() async {
    final pending = _pendingCheckout;
    if (pending == null || pending.review == null || _sendingCheckout) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('إزالة الطلب المرفوض؟'),
        content: const Text(
          'ستُزال مسودة البيع من قائمة الانتظار على هذا الجهاز.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('رجوع'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('إزالة'),
          ),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        _sendingCheckout ||
        _pendingCheckout != pending)
      return;
    try {
      pending.remove();
      setState(() {
        _pendingCheckout = PendingCheckout.firstFor(pending.scope);
        _checkoutMessage = null;
      });
      _scheduleCheckoutRetry();
    } catch (_) {
      _notice('تعذرت إزالة الطلب من قائمة الانتظار.');
    }
  }

  Widget _buildPendingCheckout() {
    final pending = _pendingCheckout!;
    final ticket = pending.body['kitchen_ticket_id'];
    final lines = pending.body['items'] as List?;
    final summary = ticket != null
        ? 'طلب المطبخ $ticket'
        : lines?.map((line) => line['product_name']).take(3).join('، ') ?? '';
    return Card(
      color: AppColors.panelSurface,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              pending.review == null
                  ? 'بيع بانتظار التأكيد • ${PendingCheckout.countFor(pending.scope)} بالانتظار'
                  : 'بيع يحتاج مراجعة',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            if (summary.isNotEmpty)
              Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis),
            if ((pending.review ?? _checkoutMessage) case final message?)
              Text(message),
            Wrap(
              children: [
                TextButton.icon(
                  onPressed: _sendingCheckout
                      ? null
                      : () => _submitPendingCheckout(manual: true),
                  icon: const Icon(Icons.refresh),
                  label: Text(
                    _sendingCheckout ? 'جارٍ الاتصال' : 'إعادة المحاولة',
                  ),
                ),
                if (pending.review != null)
                  TextButton(
                    onPressed: _sendingCheckout
                        ? null
                        : _removeRejectedCheckout,
                    child: const Text('إزالة الطلب المرفوض'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget? _buildProductImage(String imageUrl) {
    final source = imageUrl.trim();
    if (source.isEmpty) return null;
    try {
      final ImageProvider provider;
      if (source.startsWith('data:image')) {
        provider = MemoryImage(base64Decode(source.split(',').last));
      } else if (source.startsWith('https://') ||
          source.startsWith('http://')) {
        provider = NetworkImage(source);
      } else {
        return null;
      }
      return InkWell(
        onTap: () => showDialog(
          context: context,
          builder: (ctx) => Dialog(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: IconButton(
                    tooltip: 'إغلاق الصورة',
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close),
                  ),
                ),
                Flexible(
                  child: InteractiveViewer(
                    maxScale: 4,
                    child: Image(
                      image: provider,
                      fit: BoxFit.contain,
                      errorBuilder: (_, error, stack) =>
                          const Text('تعذر تحميل الصورة'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image(
            image: provider,
            width: double.infinity,
            fit: BoxFit.contain,
            errorBuilder: (_, error, stack) => const SizedBox.shrink(),
          ),
        ),
      );
    } catch (_) {
      return null;
    }
  }

  void _showProductDetails(ProductModel product) {
    showDialog<void>(
      context: context,
      builder: (_) => ProductDetailsDialog(
        product: product,
        showPurchase: appPermissions.canViewPurchasePrice,
        showProfit: appPermissions.canViewProfit,
        showMenuOption: appPermissions.has('menu.manage'),
        showRecipe:
            appPermissions.has('inventory.recipes') &&
            SystemSettingsService.visible('inventory'),
        image: _buildProductImage(product.imageUrl),
      ),
    );
  }

  Widget _buildProductCard(
    ProductModel product,
  ) => ValueListenableBuilder<Map<int, double>>(
    key: ValueKey('product-card-${product.id}'),
    valueListenable: _cardQuantitiesNotifier,
    builder: (context, quantities, _) {
      final quantity = quantities[product.id] ?? 0;
      final step = product.isWeight ? product.weightIncrementStep : 1.0;
      final controller = _getController(
        'card_qty_${product.id}',
        _formatQty(quantity),
      );
      if (double.tryParse(controller.text) != quantity)
        controller.text = _formatQty(quantity);
      final hasOptions = product.hasVariants && product.variants.isNotEmpty;
      final canAdd = !_busy && (hasOptions || quantity < product.stockQuantity);
      void addProduct() {
        if (!canAdd) return;
        if (hasOptions) {
          _showVariantPickerDialog(product);
        } else {
          _updateProductQuantity(
            product,
            (quantity + step).clamp(0, product.stockQuantity),
          );
        }
      }

      return BrandHover(
        builder: (hovered) => MouseRegion(
          cursor: canAdd ? SystemMouseCursors.click : MouseCursor.defer,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: canAdd ? addProduct : null,
            child: Container(
              key: ValueKey('product-${product.id}'),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: hovered || quantity > 0
                    ? AppColors.selectedSurface
                    : AppColors.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: hovered || quantity > 0
                      ? AppColors.accent
                      : AppColors.border,
                  width: 2,
                ),
              ),
              child: _photoCardContent(
                product,
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                product.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppColors.textPrimary,
                                  fontSize: 17,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                product.category,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        PopupMenuButton<String>(
                          tooltip: 'خيارات المنتج',
                          padding: EdgeInsets.zero,
                          icon: const Icon(Icons.more_vert, size: 20),
                          onSelected: (action) {
                            switch (action) {
                              case 'details':
                                _showProductDetails(product);
                              case 'edit':
                                _showEditProductDialog(product);
                              case 'restock':
                                _showRestockDialog(product);
                              case 'recipe':
                                _editExistingRecipe(product);
                              case 'history':
                                _showRestockHistoryDialog(product);
                              case 'print_labels':
                                _showStickerPrintDialog(product);
                              case 'delete':
                                _confirmDeleteProduct(product);
                            }
                          },
                          itemBuilder: (_) => [
                            const PopupMenuItem(
                              value: 'details',
                              child: Text('تفاصيل المنتج'),
                            ),
                            if (appPermissions.has('products.edit'))
                              const PopupMenuItem(
                                value: 'edit',
                                child: Text('تعديل المنتج'),
                              ),
                            if (appPermissions.has('inventory.recipes') &&
                                SystemSettingsService.visible('inventory'))
                              const PopupMenuItem(
                                value: 'recipe',
                                child: Text('الوصفة والتحضير'),
                              ),
                            if (!product.recipeStock &&
                                appPermissions.has('products.restock'))
                              const PopupMenuItem(
                                value: 'restock',
                                child: Text('توريد المخزون'),
                              ),
                            if (appPermissions.has('stock.history'))
                              const PopupMenuItem(
                                value: 'history',
                                child: Text('سجل التوريد'),
                              ),
                            if (appPermissions.has('products.print_labels'))
                              const PopupMenuItem(
                                value: 'print_labels',
                                child: Text('طباعة ستيكرات الباركود'),
                              ),
                            if (appPermissions.has('products.delete'))
                              const PopupMenuItem(
                                value: 'delete',
                                child: Text('حذف المنتج'),
                              ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (!product.hasVariants ||
                        product.variants.isEmpty ||
                        product.sharedPrices ||
                        product.sharedStock)
                      Wrap(
                        spacing: 10,
                        runSpacing: 4,
                        children: [
                          if (!product.hasVariants ||
                              product.variants.isEmpty ||
                              product.sharedPrices)
                            Text(
                              '${product.sellingPrice.toStringAsFixed(0)} د.ع${product.isWeight ? ' / ${product.weightUnitGrams} غم' : ''}',
                              style: TextStyle(
                                color: AppColors.textPrimary,
                                fontWeight: FontWeight.bold,
                                fontSize: 18,
                              ),
                            ),
                          if (!product.hasVariants ||
                              product.variants.isEmpty ||
                              product.sharedStock)
                            Text(
                              'المخزون: ${_formatQty(product.stockQuantity)}${product.isWeight ? ' غم' : ''}',
                              style: TextStyle(
                                color: product.stockQuantity > 5
                                    ? AppColors.stockHighText
                                    : AppColors.stockLowText,
                                fontSize: 13,
                              ),
                            ),
                        ],
                      ),
                    if (product.hasVariants && product.variants.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        'القياسات والخيارات',
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                      ...product.variants.map(
                        (variant) => Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Wrap(
                            spacing: 6,
                            children: [
                              Text(
                                variant.name,
                                style: TextStyle(
                                  color: AppColors.textPrimary,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                              ),
                              Text(
                                '${(product.sharedPrices ? product.sellingPrice : variant.sellingPrice).toStringAsFixed(0)} د.ع${product.isWeight ? ' / ${product.weightUnitGrams} غم' : ''} • المخزون: ${_formatQty(product.sharedStock ? product.stockQuantity : variant.stockQuantity)}${product.isWeight ? ' غم' : ''}',
                                style: TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if ((!product.hasVariants || product.sharedPrices) &&
                        (appPermissions.canViewPurchasePrice ||
                            appPermissions.canViewProfit))
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Wrap(
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            if (appPermissions.canViewPurchasePrice)
                              Text(
                                'شراء: ${product.purchasePrice.toStringAsFixed(0)}',
                                style: TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            if (appPermissions.canViewProfit)
                              Text(
                                'ربح الوحدة: ${product.unitProfit.toStringAsFixed(0)}',
                                style: TextStyle(
                                  color: AppColors.stockHighText,
                                  fontSize: 12,
                                ),
                              ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 16),
                    if (product.hasVariants && product.variants.isNotEmpty)
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: canAdd ? addProduct : null,
                          icon: const Icon(Icons.grid_view_rounded),
                          label: Text(
                            'فتح المجموعة (${product.variants.length})',
                          ),
                        ),
                      )
                    else ...[
                      Row(
                        children: [
                          IconButton(
                            tooltip: 'تقليل الكمية',
                            onPressed: quantity > 0
                                ? () => _updateProductQuantity(
                                    product,
                                    quantity - step,
                                  )
                                : null,
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                          Expanded(
                            child: TextField(
                              key: ValueKey('quantity-${product.id}'),
                              controller: controller,
                              textAlign: TextAlign.center,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              decoration: InputDecoration(
                                isDense: true,
                                labelText: product.isWeight
                                    ? 'الوزن (غم)'
                                    : 'الكمية',
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onChanged: (value) {
                                final number = double.tryParse(value);
                                if (number != null)
                                  _updateProductQuantity(product, number);
                              },
                            ),
                          ),
                          IconButton(
                            tooltip: 'زيادة الكمية',
                            onPressed: quantity >= product.stockQuantity
                                ? null
                                : () => _updateProductQuantity(
                                    product,
                                    (quantity + step).clamp(
                                      0,
                                      product.stockQuantity,
                                    ),
                                  ),
                            icon: Icon(
                              Icons.add_circle_outline,
                              color: AppColors.primaryLight,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          key: ValueKey('add-product-${product.id}'),
                          onPressed: canAdd ? addProduct : null,
                          icon: const Icon(Icons.add_shopping_cart, size: 18),
                          label: Text(
                            product.stockQuantity <= 0
                                ? 'نفد المخزون'
                                : quantity >= product.stockQuantity
                                ? 'الكمية المتاحة بالسلة'
                                : 'إضافة للسلة',
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _photoCardContent(ProductModel product, Widget body) {
    final image = _buildProductImage(product.imageUrl);
    return image == null ? body : ProductPhotoBody(image: image, body: body);
  }

  final _productSearch = TextEditingController();

  Widget _buildProductsArea({List<Widget> toolbarActions = const []}) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _productSearch,
                onChanged: (value) {
                  _searchDebounce?.cancel();
                  _searchDebounce = Timer(
                    const Duration(milliseconds: 400),
                    () {
                      if (!mounted) return;
                      _searchQuery = value;
                      _loadProducts();
                    },
                  );
                },
                decoration: InputDecoration(
                  hintText:
                      'ابحث بالاسم أو القياس أو الفئة أو السعر أو الباركود',
                  prefixIcon: const Icon(Icons.search),
                  filled: true,
                  fillColor: AppColors.background,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            if (toolbarActions.isNotEmpty) ...[
              const SizedBox(width: 8),
              ...toolbarActions,
            ],
            if (appPermissions.has('catalog.manage')) ...[
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'إدارة الفئات وترتيبها',
                onPressed: _showCatalogManagementDialog,
                icon: const Icon(Icons.category_outlined),
              ),
            ],
            if (appPermissions.canManageProducts) ...[
              const SizedBox(width: 8),
              IconButton.filled(
                tooltip: 'إضافة منتج',
                onPressed: _showAddProductDialog,
                icon: const Icon(Icons.add),
              ),
            ],
            IconButton(
              tooltip: 'تحديث المنتجات',
              onPressed: _loadProducts,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
      ),
      SizedBox(
        height: 48,
        child: ListView.separated(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          scrollDirection: Axis.horizontal,
          itemCount: _productCategories.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (context, index) {
            final category = _productCategories[index];
            final selected = category == _selectedProductCategory;
            return ChoiceChip(
              label: Text(category),
              selected: selected,
              onSelected: (_) =>
                  setState(() => _selectedProductCategory = category),
              selectedColor: AppColors.accent,
              backgroundColor: AppColors.surface,
              labelStyle: TextStyle(
                color: AppColors.textPrimary,
                fontWeight: FontWeight.w600,
              ),
              side: BorderSide(color: AppColors.border),
            );
          },
        ),
      ),
      Expanded(
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _products
                  .where(
                    (product) =>
                        _selectedProductCategory == 'الكل' ||
                        product.category == _selectedProductCategory,
                  )
                  .isEmpty
            ? _emptyState(
                Icons.inventory_2_outlined,
                _selectedProductCategory == 'الكل'
                    ? 'لا توجد منتجات مطابقة حالياً'
                    : 'لا توجد منتجات في فئة $_selectedProductCategory',
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  final columns = (constraints.maxWidth / 300).floor().clamp(
                    1,
                    6,
                  );
                  return SingleChildScrollView(
                    key: const PageStorageKey('pos-products'),
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: ProductMasonry(
                      columns: columns,
                      spans: _products
                          .where(
                            (product) =>
                                _selectedProductCategory == 'الكل' ||
                                product.category == _selectedProductCategory,
                          )
                          .map(
                            (p) =>
                                _buildProductImage(p.imageUrl) == null ? 1 : 2,
                          )
                          .toList(),
                      children: _products
                          .where(
                            (product) =>
                                _selectedProductCategory == 'الكل' ||
                                product.category == _selectedProductCategory,
                          )
                          .map(_buildProductCard)
                          .toList(),
                    ),
                  );
                },
              ),
      ),
    ],
  );

  Widget _buildCartPanel(double cartWidth, double scale) => Align(
    alignment: Alignment.topCenter,
    child: SizedBox(
      key: const ValueKey('pos-cart-panel'),
      width: cartWidth,
      height: double.infinity,
      child: LayoutBuilder(
        builder: (context, bounds) {
          if (bounds.maxWidth <= 0 || bounds.maxHeight <= 0) {
            return const SizedBox.shrink();
          }
          final contentScale = scale.clamp(0.0, bounds.maxWidth / 300);
          return FittedBox(
            fit: BoxFit.contain,
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: bounds.maxWidth / contentScale,
              height: bounds.maxHeight / contentScale,
              child: _panel(_buildCartArea()),
            ),
          );
        },
      ),
    ),
  );

  Widget _buildCartArea() => AnimatedBuilder(
    animation: Listenable.merge([_cartNotifier, _globalDiscountNotifier]),
    builder: (context, _) {
      final cost = _cart.fold(0.0, (sum, item) => sum + item.totalPurchaseCost);
      final selling = _cart.fold(
        0.0,
        (sum, item) => sum + item.totalSellingAmount,
      );
      final discount =
          _cart.fold(0.0, (sum, item) => sum + item.totalDiscountAmount) +
          _globalDiscount;
      final total = selling - discount;
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Row(
              children: [
                Icon(
                  Icons.shopping_bag_outlined,
                  color: AppColors.primaryLight,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _activeTable == null
                        ? 'تفاصيل الطلب والسلة'
                        : 'طلب ${_activeTable!['name']}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (_cart.isNotEmpty)
                  TextButton(
                    onPressed: _clearCart,
                    child: const Text(
                      'مسح',
                      style: TextStyle(color: AppColors.danger),
                    ),
                  ),
              ],
            ),
          ),
          Divider(height: 1, color: AppColors.border),
          Expanded(
            child: LayoutBuilder(
              builder: (context, area) => Column(
                children: [
                  Expanded(
                    child: CustomScrollView(
                      key: const PageStorageKey('pos-cart'),
                      slivers: [
                        if (_cart.isNotEmpty)
                          SliverToBoxAdapter(
                            child: Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: ExportMenu(
                                path: '/api/cart/export',
                                label: 'تصدير السلة كمسودة',
                                body: {
                                  'items': _cart
                                      .map((i) => i.toJson())
                                      .toList(),
                                  'global_discount': _globalDiscount,
                                },
                              ),
                            ),
                          ),
                        if (_cart.isEmpty && _saleGames.isEmpty)
                          SliverToBoxAdapter(
                            child: _emptyState(
                              Icons.shopping_bag_outlined,
                              'السلة فارغة\nاختر منتجات لإضافتها إلى الطلب',
                            ),
                          ),
                        for (final session in _saleGames)
                          SliverToBoxAdapter(
                            child: ListTile(
                              leading: const Icon(
                                Icons.sports_esports_outlined,
                              ),
                              title: Text('${session['name']}'),
                              subtitle: Text(
                                session['paused'] == true
                                    ? 'متوقفة مؤقتاً'
                                    : session['running'] == true
                                    ? 'الوقت مستمر'
                                    : '${session['minutes']} دقيقة • ${session['amount']} د.ع',
                              ),
                              trailing:
                                  session['running'] != true &&
                                      session['paused'] != true
                                  ? PopupMenuButton<bool>(
                                      tooltip: 'خيارات جلسة اللعب',
                                      enabled: !_busy,
                                      onSelected: (remove) => _changeCartGame(
                                        session,
                                        remove: remove,
                                      ),
                                      itemBuilder: (_) => const [
                                        PopupMenuItem(
                                          value: false,
                                          child: Text('تعديل مدة اللعب'),
                                        ),
                                        PopupMenuItem(
                                          value: true,
                                          child: Text('إزالة الجلسة من السلة'),
                                        ),
                                      ],
                                    )
                                  : null,
                            ),
                          ),
                        SliverPadding(
                          padding: const EdgeInsets.all(10),
                          sliver: SliverList(
                            delegate: SliverChildBuilderDelegate((
                              context,
                              index,
                            ) {
                              final item = _cart[index];
                              return CartItemWidget(
                                key: ValueKey('cart-${item.product.id}'),
                                item: item,
                                onUpdate: () {
                                  _cartNotifier.value = List.from(_cart);
                                  _debouncedSaveTableOrder();
                                },
                                onUpdateQuantity: _updateProductQuantity,
                              );
                            }, childCount: _cart.length),
                          ),
                        ),
                      ],
                    ),
                  ),
                  ConstrainedBox(
                    key: const ValueKey('pinned-cart-summary'),
                    constraints: BoxConstraints(
                      maxHeight: area.maxHeight * .58,
                    ),
                    child: SingleChildScrollView(
                      key: const PageStorageKey('cart-summary-scroll'),
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                      child: CartSummaryWidget(
                        totalCostSum: cost,
                        totalSellingSum: selling,
                        totalDiscountSum: discount,
                        totalFinalAmount: total,
                        totalNetProfitSum: total - cost,
                        totalItems: _cart.length,
                        canViewPurchasePrice:
                            appPermissions.canViewPurchasePrice,
                        canViewProfit: appPermissions.canViewProfit,
                        onUpdateTotalSelling: (value) {
                          _updateCartFinalTotal(value);
                          _debouncedSaveTableOrder();
                        },
                        onUpdateTotalDiscount: (value) {
                          _updateCartTotalDiscount(value);
                          _debouncedSaveTableOrder();
                        },
                        onUpdateFinalTotal: (value) {
                          _updateCartFinalTotal(value);
                          _debouncedSaveTableOrder();
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.panelSurface,
              border: Border(top: BorderSide(color: AppColors.border)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (appPermissions.has('tables.edit') &&
                    (_cart.isNotEmpty || _saleGames.isNotEmpty))
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _transferAccount,
                    icon: const Icon(Icons.swap_horiz),
                    label: const Text('نقل أو دمج الحساب'),
                  ),
                if (_activeTable != null)
                  TextButton.icon(
                    onPressed: _busy ? null : _refreshTableGames,
                    icon: const Icon(Icons.sports_esports_outlined, size: 16),
                    label: const Text('تحديث جلسات الطاولة'),
                  ),
                if (_kitchenStatus != null)
                  TextButton.icon(
                    onPressed: _busy ? null : () => _refreshKitchenDraft(),
                    icon: const Icon(Icons.refresh, size: 16),
                    label: Text(_kitchenStatus!),
                  ),
                if (SystemSettingsService.kitchenEnabled &&
                    appPermissions.has('kitchen.send') &&
                    _cart.any(
                      (item) =>
                          item.product.needsPrep ||
                          _products.any(
                            (p) => p.id == item.product.id && p.needsPrep,
                          ),
                    ))
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _sendToKitchen,
                    icon: const Icon(Icons.restaurant_menu),
                    label: const Text('إرسال للمطبخ'),
                  ),
                FilledButton.icon(
                  key: const ValueKey('checkout'),
                  onPressed:
                      (_cart.isEmpty && _saleGames.isEmpty) ||
                          !appPermissions.has('sales.create')
                      ? null
                      : _completeCheckout,
                  icon: const Icon(Icons.check_circle_outline),
                  label: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text(
                      'إكمال الطلب • ${(total + _gameCheckoutAmount).toStringAsFixed(0)} د.ع',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _sectionTabs(
    bool compact,
  ) => ValueListenableBuilder<List<CartItemModel>>(
    valueListenable: _cartNotifier,
    builder: (context, cart, _) => _panel(
      Padding(
        padding: const EdgeInsets.all(4),
        child: Row(
          children: [
            for (final section in [
              (0, Icons.grid_view_rounded, 'المنتجات'),
              if (SystemSettingsService.visible('tables') &&
                  appPermissions.has('tables.view'))
                (1, Icons.table_restaurant_outlined, 'الطاولات'),
              if (_showKitchenQueue)
                (_kitchenSection, Icons.soup_kitchen_outlined, 'قيد التحضير'),
              if (compact)
                (2, Icons.shopping_bag_outlined, 'السلة (${cart.length})'),
            ])
              Expanded(
                child: TextButton(
                  key: ValueKey('pos-section-${section.$1}'),
                  onPressed: () => _selectSection(section.$1),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 12,
                    ),
                    backgroundColor:
                        (_selectedTabIndex == section.$1 ||
                            !compact &&
                                _selectedTabIndex == 2 &&
                                section.$1 == 0)
                        ? AppColors.primaryLight.withValues(alpha: .10)
                        : Colors.transparent,
                    foregroundColor: AppColors.textPrimary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(section.$2, size: 18, color: AppColors.primaryLight),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          section.$3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Preserve the cart appearance of a Windows display at 150% scaling.
            final cartScale =
                !kIsWeb && defaultTargetPlatform == TargetPlatform.windows
                ? _cartReferencePixelRatio /
                      MediaQuery.devicePixelRatioOf(context)
                : 1.0;
            final cartWidth = _cartDesignWidth * cartScale;
            final compact =
                constraints.maxWidth <
                cartWidth +
                    _minimumProductsWidth +
                    2 * _widePagePadding +
                    _columnGap;
            final actionsInProductToolbar =
                !compact && (_selectedTabIndex == 0 || _selectedTabIndex == 2);
            final receiptButton =
                _lastReceiptScope == ApiService.checkoutScope &&
                    _lastReceipt != null
                ? TextButton.icon(
                    icon: const Icon(Icons.receipt_long_outlined),
                    label: const Text('آخر وصل بيع'),
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => SaleReceiptDialog(sale: _lastReceipt!),
                    ),
                  )
                : null;
            final gameButton =
                SystemSettingsService.visible('games') &&
                    appPermissions.has('games.view') &&
                    appPermissions.has('sales.create') &&
                    (_activeTable == null || appPermissions.has('tables.edit'))
                ? TextButton.icon(
                    onPressed: _busy ? null : _showGamePicker,
                    icon: const Icon(Icons.sports_esports_outlined),
                    label: const Text('إضافة لعب'),
                  )
                : null;
            return Stack(
              children: [
                Padding(
                  padding: compact
                      ? const EdgeInsets.all(10)
                      : const EdgeInsets.fromLTRB(
                          _widePagePadding,
                          10,
                          _widePagePadding,
                          _widePagePadding,
                        ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!compact) ...[
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'المبيعات والطاولات',
                                style: TextStyle(
                                  color: AppColors.textPrimary,
                                  fontSize: 22,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            if (!actionsInProductToolbar &&
                                receiptButton != null)
                              receiptButton,
                          ],
                        ),
                        const SizedBox(height: 8),
                      ],
                      if (compact && receiptButton != null)
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: receiptButton,
                        ),
                      if (_pendingCheckout != null) _buildPendingCheckout(),
                      if (compact &&
                          _activeTable == null &&
                          gameButton != null &&
                          (_selectedTabIndex == 0 || _selectedTabIndex == 2))
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: gameButton,
                        ),
                      if (_activeTable != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _panel(
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 4,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.table_restaurant_outlined,
                                        color: AppColors.primaryLight,
                                        size: 20,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          'طلب ${_activeTable!['name']}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      if (!compact &&
                                          !actionsInProductToolbar &&
                                          gameButton != null)
                                        gameButton,
                                      if (!compact &&
                                          appPermissions.has('tables.edit'))
                                        TextButton.icon(
                                          onPressed: _busy
                                              ? null
                                              : _transferAccount,
                                          icon: const Icon(
                                            Icons.swap_horiz,
                                            size: 18,
                                          ),
                                          label: const Text('نقل الحساب'),
                                        ),
                                      TextButton.icon(
                                        onPressed: _returnToTables,
                                        icon: const Icon(
                                          Icons.arrow_back,
                                          size: 18,
                                        ),
                                        label: const Text('حفظ ورجوع'),
                                      ),
                                    ],
                                  ),
                                  if (compact && gameButton != null) gameButton,
                                ],
                              ),
                            ),
                          ),
                        ),
                      _sectionTabs(compact),
                      const SizedBox(height: 12),
                      Expanded(
                        child: compact
                            ? IndexedStack(
                                index: _selectedTabIndex,
                                children: [
                                  _panel(_buildProductsArea()),
                                  _panel(_buildTableSections()),
                                  _buildCartPanel(cartWidth, cartScale),
                                  if (_showKitchenQueue)
                                    _panel(_buildKitchenQueue()),
                                ],
                              )
                            : Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(
                                    child: _panel(
                                      IndexedStack(
                                        index:
                                            _selectedTabIndex ==
                                                    _kitchenSection &&
                                                _showKitchenQueue
                                            ? 2
                                            : _selectedTabIndex == 1
                                            ? 1
                                            : 0,
                                        children: [
                                          _buildProductsArea(
                                            toolbarActions: [
                                              if (actionsInProductToolbar) ...[
                                                if (receiptButton != null)
                                                  receiptButton,
                                                if (gameButton != null)
                                                  gameButton,
                                              ],
                                            ],
                                          ),
                                          _buildTableSections(),
                                          if (_showKitchenQueue)
                                            _buildKitchenQueue(),
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (_selectedTabIndex != 1 ||
                                      !_showTableGames) ...[
                                    const SizedBox(width: _columnGap),
                                    _buildCartPanel(cartWidth, cartScale),
                                  ],
                                ],
                              ),
                      ),
                    ],
                  ),
                ),
                if (_busy)
                  Positioned.fill(
                    child: AbsorbPointer(
                      child: ColoredBox(
                        color: AppColors.surface.withValues(alpha: .8),
                        child: const Center(child: CircularProgressIndicator()),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

class CartSummaryWidget extends StatefulWidget {
  final double totalCostSum;
  final double totalSellingSum;
  final double totalDiscountSum;
  final double totalFinalAmount;
  final double totalNetProfitSum;
  final int totalItems;
  final bool canViewPurchasePrice;
  final bool canViewProfit;
  final Function(double) onUpdateTotalSelling;
  final Function(double) onUpdateTotalDiscount;
  final Function(double) onUpdateFinalTotal;

  const CartSummaryWidget({
    Key? key,
    required this.totalCostSum,
    required this.totalSellingSum,
    required this.totalDiscountSum,
    required this.totalFinalAmount,
    required this.totalNetProfitSum,
    required this.totalItems,
    required this.canViewPurchasePrice,
    required this.canViewProfit,
    required this.onUpdateTotalSelling,
    required this.onUpdateTotalDiscount,
    required this.onUpdateFinalTotal,
  }) : super(key: key);

  @override
  _CartSummaryWidgetState createState() => _CartSummaryWidgetState();
}

class _CartSummaryWidgetState extends State<CartSummaryWidget> {
  late TextEditingController _sumSellCtrl;
  late TextEditingController _sumDiscCtrl;
  late TextEditingController _sumFinalCtrl;
  bool _isExpanded = false;

  void _onThemeChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _sumSellCtrl = TextEditingController(
      text: widget.totalSellingSum.toStringAsFixed(0),
    );
    _sumDiscCtrl = TextEditingController(
      text: widget.totalDiscountSum.toStringAsFixed(0),
    );
    _sumFinalCtrl = TextEditingController(
      text: widget.totalFinalAmount.toStringAsFixed(0),
    );
    ThemeService.themeModeNotifier.addListener(_onThemeChanged);
  }

  @override
  void didUpdateWidget(CartSummaryWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    String ss = widget.totalSellingSum.toStringAsFixed(0);
    if (_sumSellCtrl.text != ss) _sumSellCtrl.text = ss;

    String sd = widget.totalDiscountSum.toStringAsFixed(0);
    if (_sumDiscCtrl.text != sd) _sumDiscCtrl.text = sd;

    String sf = widget.totalFinalAmount.toStringAsFixed(0);
    if (_sumFinalCtrl.text != sf) _sumFinalCtrl.text = sf;
  }

  @override
  void dispose() {
    ThemeService.themeModeNotifier.removeListener(_onThemeChanged);
    _sumSellCtrl.dispose();
    _sumDiscCtrl.dispose();
    _sumFinalCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      color: AppColors.background,
      margin: const EdgeInsets.only(top: 8, bottom: 0),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppColors.border.withValues(alpha: 0.6)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Top Row
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    'المجموع الكلي للطلب',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: AppSizes.fontLarge,
                    ),
                  ),
                ),
                Text(
                  '(${widget.totalItems} منتجات)',
                  style: TextStyle(
                    color: AppColors.textGray,
                    fontSize: AppSizes.fontNormal,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Total Selling Display
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 12,
              runSpacing: 6,
              children: [
                Text(
                  'السعر الكلي:',
                  style: TextStyle(
                    color: AppColors.textGray,
                    fontSize: AppSizes.fontNormal,
                  ),
                ),
                Text(
                  '${widget.totalSellingSum.toStringAsFixed(0)} د.ع',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: AppSizes.fontMedium,
                  ),
                ),
              ],
            ),

            if (widget.totalDiscountSum > 0)
              Padding(
                padding: const EdgeInsets.only(top: 8.0),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    const Text(
                      'الخصم الكلي:',
                      style: TextStyle(
                        color: AppColors.warning,
                        fontSize: AppSizes.fontNormal,
                      ),
                    ),
                    Text(
                      '-${widget.totalDiscountSum.toStringAsFixed(0)} د.ع',
                      style: const TextStyle(
                        color: AppColors.warning,
                        fontWeight: FontWeight.bold,
                        fontSize: AppSizes.fontMedium,
                      ),
                    ),
                  ],
                ),
              ),

            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 12,
              runSpacing: 6,
              children: [
                Text(
                  'السعر النهائي للطلب:',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: AppSizes.fontNormal,
                  ),
                ),
                Text(
                  '${widget.totalFinalAmount.toStringAsFixed(0)} د.ع',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: AppSizes.fontLarge,
                  ),
                ),
              ],
            ),

            Divider(color: AppColors.border, height: 24),

            // Show Details Button
            Center(
              child: TextButton.icon(
                icon: Icon(
                  _isExpanded ? Icons.expand_less : Icons.expand_more,
                  color: AppColors.primaryLight,
                  size: 20,
                ),
                label: Text(
                  _isExpanded ? 'إخفاء التفاصيل' : 'عرض التفاصيل',
                  style: TextStyle(color: AppColors.textPrimary),
                ),
                onPressed: () {
                  setState(() {
                    _isExpanded = !_isExpanded;
                  });
                },
              ),
            ),

            if (_isExpanded) ...[
              const SizedBox(height: 12),

              if (widget.canViewPurchasePrice) ...[
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    Text(
                      'مجموع سعر الشراء:',
                      style: TextStyle(
                        color: AppColors.textGray,
                        fontSize: AppSizes.fontNormal,
                      ),
                    ),
                    Text(
                      '${widget.totalCostSum.toStringAsFixed(0)} (ثابتة)',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: AppSizes.fontNormal,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],

              // Edit Total Selling
              Row(
                children: [
                  SizedBox(
                    width: 90,
                    child: Text(
                      'سعر البيع الكلي:',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: AppSizes.fontNormal,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.remove_circle,
                      color: AppColors.primaryLight,
                      size: 20,
                    ),
                    onPressed: () => widget.onUpdateTotalSelling(
                      widget.totalSellingSum - 500,
                    ),
                  ),
                  Expanded(
                    child: SizedBox(
                      height: 32,
                      child: TextField(
                        controller: _sumSellCtrl,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: AppSizes.fontNormal,
                          fontWeight: FontWeight.bold,
                        ),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: AppColors.surface,
                          contentPadding: EdgeInsets.symmetric(vertical: 2),
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (val) {
                          final f = double.tryParse(val);
                          if (f != null) widget.onUpdateTotalSelling(f);
                        },
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.add_circle,
                      color: AppColors.primaryLight,
                      size: 20,
                    ),
                    onPressed: () => widget.onUpdateTotalSelling(
                      widget.totalSellingSum + 500,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Edit Total Discount
              Row(
                children: [
                  const SizedBox(
                    width: 90,
                    child: Text(
                      'الخصم الكلي:',
                      style: TextStyle(
                        color: AppColors.warning,
                        fontSize: AppSizes.fontNormal,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.remove_circle,
                      color: AppColors.warning,
                      size: 20,
                    ),
                    onPressed: () => widget.onUpdateTotalDiscount(
                      widget.totalDiscountSum - 250,
                    ),
                  ),
                  Expanded(
                    child: SizedBox(
                      height: 32,
                      child: TextField(
                        controller: _sumDiscCtrl,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: AppColors.warning,
                          fontSize: AppSizes.fontNormal,
                          fontWeight: FontWeight.bold,
                        ),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: AppColors.surface,
                          contentPadding: EdgeInsets.symmetric(vertical: 2),
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (val) {
                          final d = double.tryParse(val);
                          if (d != null) widget.onUpdateTotalDiscount(d);
                        },
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.add_circle,
                      color: AppColors.warning,
                      size: 20,
                    ),
                    onPressed: () => widget.onUpdateTotalDiscount(
                      widget.totalDiscountSum + 250,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Edit Final Amount
              Row(
                children: [
                  SizedBox(
                    width: 90,
                    child: Text(
                      'السعر النهائي:',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: AppSizes.fontNormal,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.remove_circle,
                      color: AppColors.primaryLight,
                      size: 20,
                    ),
                    onPressed: () => widget.onUpdateFinalTotal(
                      (widget.totalFinalAmount - 250).clamp(0, 9999999),
                    ),
                  ),
                  Expanded(
                    child: SizedBox(
                      height: 32,
                      child: TextField(
                        controller: _sumFinalCtrl,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: AppSizes.fontLarge,
                          fontWeight: FontWeight.bold,
                        ),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: AppColors.surface,
                          contentPadding: EdgeInsets.symmetric(vertical: 2),
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (val) {
                          final f = double.tryParse(val);
                          if (f != null) widget.onUpdateFinalTotal(f);
                        },
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.add_circle,
                      color: AppColors.primaryLight,
                      size: 20,
                    ),
                    onPressed: () => widget.onUpdateFinalTotal(
                      (widget.totalFinalAmount + 250).clamp(0, 9999999),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              if (widget.canViewProfit) ...[
                Divider(color: AppColors.border, height: 16),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    const Text(
                      'مجموع صافي الربح:',
                      style: TextStyle(
                        color: AppColors.success,
                        fontSize: AppSizes.fontNormal,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      '${widget.totalNetProfitSum.toStringAsFixed(0)}',
                      style: const TextStyle(
                        color: AppColors.success,
                        fontWeight: FontWeight.bold,
                        fontSize: AppSizes.fontLarge,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class CartItemWidget extends StatefulWidget {
  final CartItemModel item;
  final VoidCallback onUpdate;
  final void Function(ProductModel, double, {ProductVariantModel? variant})
  onUpdateQuantity;

  const CartItemWidget({
    Key? key,
    required this.item,
    required this.onUpdate,
    required this.onUpdateQuantity,
  }) : super(key: key);

  @override
  State<CartItemWidget> createState() => _CartItemWidgetState();
}

class _CartItemWidgetState extends State<CartItemWidget> {
  bool _isExpanded = false;

  late TextEditingController _qtyCtrl;
  late TextEditingController _unitDiscountCtrl;
  late TextEditingController _discountCtrl;
  late TextEditingController _totalCtrl;

  void _onThemeChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _initControllers();
    ThemeService.themeModeNotifier.addListener(_onThemeChanged);
  }

  void _initControllers() {
    String qStr = widget.item.quantity == widget.item.quantity.toInt()
        ? widget.item.quantity.toInt().toString()
        : widget.item.quantity.toString();
    _qtyCtrl = TextEditingController(text: qStr);
    _unitDiscountCtrl = TextEditingController(
      text: widget.item.discount.toStringAsFixed(0),
    );
    _discountCtrl = TextEditingController(
      text: widget.item.totalDiscountAmount.toStringAsFixed(0),
    );
    _totalCtrl = TextEditingController(
      text: widget.item.totalPrice.toStringAsFixed(0),
    );
  }

  @override
  void didUpdateWidget(CartItemWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    String qStr = widget.item.quantity == widget.item.quantity.toInt()
        ? widget.item.quantity.toInt().toString()
        : widget.item.quantity.toString();
    if (_qtyCtrl.text != qStr) _qtyCtrl.text = qStr;

    String udStr = widget.item.discount.toStringAsFixed(0);
    if (_unitDiscountCtrl.text != udStr) _unitDiscountCtrl.text = udStr;

    String dStr = widget.item.totalDiscountAmount.toStringAsFixed(0);
    if (_discountCtrl.text != dStr) _discountCtrl.text = dStr;

    String tStr = widget.item.totalPrice.toStringAsFixed(0);
    if (_totalCtrl.text != tStr) _totalCtrl.text = tStr;
  }

  @override
  void dispose() {
    ThemeService.themeModeNotifier.removeListener(_onThemeChanged);
    _qtyCtrl.dispose();
    _unitDiscountCtrl.dispose();
    _discountCtrl.dispose();
    _totalCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      color: AppColors.background,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppColors.border.withOpacity(0.6)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Item Name & Delete Button
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    widget.item.displayName,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: AppSizes.fontLarge,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(
                    Icons.close,
                    color: AppColors.danger,
                    size: 18,
                  ),
                  onPressed: () => widget.onUpdateQuantity(
                    widget.item.product,
                    0,
                    variant: widget.item.variant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),

            // 1. Quantity Field
            Row(
              children: [
                SizedBox(
                  width: 80,
                  child: Text(
                    'الكمية/الوزن:',
                    style: TextStyle(
                      color: AppColors.textGray,
                      fontSize: AppSizes.fontNormal,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(
                    Icons.remove_circle,
                    color: AppColors.danger,
                    size: 20,
                  ),
                  onPressed: () => widget.onUpdateQuantity(
                    widget.item.product,
                    widget.item.quantity -
                        (widget.item.product.isWeight
                            ? widget.item.product.weightIncrementStep
                            : 1.0),
                    variant: widget.item.variant,
                  ),
                ),
                Expanded(
                  child: SizedBox(
                    height: 32,
                    child: TextField(
                      controller: _qtyCtrl,
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: AppSizes.fontNormal,
                        fontWeight: FontWeight.bold,
                      ),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: AppColors.surface,
                        contentPadding: EdgeInsets.symmetric(vertical: 2),
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (val) {
                        final q = double.tryParse(val) ?? 0;
                        widget.onUpdateQuantity(
                          widget.item.product,
                          q,
                          variant: widget.item.variant,
                        );
                      },
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(
                    Icons.add_circle,
                    color: AppColors.success,
                    size: 20,
                  ),
                  onPressed: () => widget.onUpdateQuantity(
                    widget.item.product,
                    widget.item.quantity +
                        (widget.item.product.isWeight
                            ? widget.item.product.weightIncrementStep
                            : 1.0),
                    variant: widget.item.variant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Total Price Text
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 12,
              runSpacing: 6,
              children: [
                Text(
                  'المبلغ:',
                  style: TextStyle(
                    color: AppColors.textGray,
                    fontSize: AppSizes.fontNormal,
                  ),
                ),
                Text(
                  '${widget.item.totalSellingAmount.toStringAsFixed(0)} د.ع',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: AppSizes.fontMedium,
                  ),
                ),
              ],
            ),

            // Discount Text (if any)
            if (widget.item.totalDiscountAmount > 0)
              Padding(
                padding: const EdgeInsets.only(top: 4.0),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    const Text(
                      'مجموع الخصم:',
                      style: TextStyle(
                        color: AppColors.warning,
                        fontSize: AppSizes.fontNormal,
                      ),
                    ),
                    Text(
                      '-${widget.item.totalDiscountAmount.toStringAsFixed(0)} د.ع',
                      style: const TextStyle(
                        color: AppColors.warning,
                        fontWeight: FontWeight.bold,
                        fontSize: AppSizes.fontMedium,
                      ),
                    ),
                  ],
                ),
              ),

            const SizedBox(height: 4),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 12,
              runSpacing: 6,
              children: [
                Text(
                  'السعر النهائي:',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: AppSizes.fontNormal,
                  ),
                ),
                Text(
                  '${widget.item.totalPrice.toStringAsFixed(0)} د.ع',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: AppSizes.fontMedium,
                  ),
                ),
              ],
            ),

            Divider(color: AppColors.border, height: 24),

            // Show Details Button
            Center(
              child: TextButton.icon(
                icon: Icon(
                  _isExpanded ? Icons.expand_less : Icons.expand_more,
                  color: AppColors.primaryLight,
                  size: 20,
                ),
                label: Text(
                  _isExpanded ? 'إخفاء التفاصيل' : 'عرض التفاصيل',
                  style: TextStyle(color: AppColors.textPrimary),
                ),
                onPressed: () {
                  setState(() {
                    _isExpanded = !_isExpanded;
                  });
                },
              ),
            ),

            if (_isExpanded) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.border),
                ),
                child: Wrap(
                  spacing: 16,
                  runSpacing: 8,
                  children: [
                    Text(
                      'الكمية: ${widget.item.quantity}',
                      style: TextStyle(color: AppColors.textGray),
                    ),
                    if (appPermissions.canViewPurchasePrice)
                      Text(
                        'شراء: ${widget.item.unitPurchasePrice.toStringAsFixed(0)} د.ع',
                        style: TextStyle(color: AppColors.textGray),
                      ),
                    Text(
                      'بيع: ${widget.item.unitSellingPrice.toStringAsFixed(0)} د.ع',
                      style: TextStyle(color: AppColors.textPrimary),
                    ),
                    if (appPermissions.canViewPurchasePrice)
                      Text(
                        'كلفة الشراء: ${widget.item.totalPurchaseCost.toStringAsFixed(0)} د.ع',
                        style: TextStyle(color: AppColors.textGray),
                      ),
                    Text(
                      'الخصم: ${widget.item.totalDiscountAmount.toStringAsFixed(0)} د.ع',
                      style: TextStyle(color: AppColors.warning),
                    ),
                    Text(
                      'الإجمالي: ${widget.item.totalPrice.toStringAsFixed(0)} د.ع',
                      style: TextStyle(
                        color: AppColors.success,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (appPermissions.canViewProfit)
                      Text(
                        'الربح: ${widget.item.netProfit.toStringAsFixed(0)} د.ع',
                        style: TextStyle(
                          color: AppColors.historyIcon,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              // Unit Discount Field Editable
              Row(
                children: [
                  const SizedBox(
                    width: 80,
                    child: Text(
                      'خصم الوحدة:',
                      style: TextStyle(
                        color: AppColors.warning,
                        fontSize: AppSizes.fontNormal,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.remove,
                      color: AppColors.warning,
                      size: 18,
                    ),
                    onPressed: () {
                      widget.item.discount = (widget.item.discount - 100).clamp(
                        0,
                        9999999,
                      );
                      widget.onUpdate();
                    },
                  ),
                  Expanded(
                    child: SizedBox(
                      height: 32,
                      child: TextField(
                        controller: _unitDiscountCtrl,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: AppColors.warning,
                          fontSize: AppSizes.fontNormal,
                          fontWeight: FontWeight.bold,
                        ),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: AppColors.surface,
                          contentPadding: EdgeInsets.symmetric(vertical: 2),
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (val) {
                          final d = double.tryParse(val) ?? 0;
                          widget.item.discount = d;
                          widget.onUpdate();
                        },
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.add,
                      color: AppColors.warning,
                      size: 18,
                    ),
                    onPressed: () {
                      widget.item.discount += 100;
                      widget.onUpdate();
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Total Discount Field Editable
              Row(
                children: [
                  const SizedBox(
                    width: 80,
                    child: Text(
                      'الخصم الكلي:',
                      style: TextStyle(
                        color: AppColors.warning,
                        fontSize: AppSizes.fontNormal,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.remove,
                      color: AppColors.warning,
                      size: 18,
                    ),
                    onPressed: () {
                      widget.item.totalDiscountAmount =
                          (widget.item.totalDiscountAmount - 100).clamp(
                            0,
                            9999999,
                          );
                      widget.onUpdate();
                    },
                  ),
                  Expanded(
                    child: SizedBox(
                      height: 32,
                      child: TextField(
                        controller: _discountCtrl,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: AppColors.warning,
                          fontSize: AppSizes.fontNormal,
                          fontWeight: FontWeight.bold,
                        ),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: AppColors.surface,
                          contentPadding: EdgeInsets.symmetric(vertical: 2),
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (val) {
                          final d = double.tryParse(val) ?? 0;
                          widget.item.totalDiscountAmount = d;
                          widget.onUpdate();
                        },
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.add,
                      color: AppColors.warning,
                      size: 18,
                    ),
                    onPressed: () {
                      widget.item.totalDiscountAmount += 100;
                      widget.onUpdate();
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Total Price Editable
              Row(
                children: [
                  SizedBox(
                    width: 80,
                    child: Text(
                      'السعر النهائي:',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: AppSizes.fontNormal,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.remove,
                      color: AppColors.primaryLight,
                      size: 18,
                    ),
                    onPressed: () {
                      widget.item.totalPrice = (widget.item.totalPrice - 250)
                          .clamp(0, 9999999);
                      widget.onUpdate();
                    },
                  ),
                  Expanded(
                    child: SizedBox(
                      height: 32,
                      child: TextField(
                        controller: _totalCtrl,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: AppSizes.fontNormal,
                          fontWeight: FontWeight.bold,
                        ),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: AppColors.surface,
                          contentPadding: EdgeInsets.symmetric(vertical: 2),
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (val) {
                          final t = double.tryParse(val);
                          if (t != null) {
                            widget.item.totalPrice = t;
                            widget.onUpdate();
                          }
                        },
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.add,
                      color: AppColors.primaryLight,
                      size: 18,
                    ),
                    onPressed: () {
                      widget.item.totalPrice += 250;
                      widget.onUpdate();
                    },
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
