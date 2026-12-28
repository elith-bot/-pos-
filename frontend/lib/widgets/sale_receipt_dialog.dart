import 'dart:convert';

import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../services/local_store_native.dart'
    if (dart.library.html) '../services/local_store_web.dart'
    as preferences;
import '../services/system_settings_service.dart';

class SaleReceiptDialog extends StatefulWidget {
  const SaleReceiptDialog({
    super.key,
    required this.sale,
    this.afterCheckout = false,
  });

  final Map<String, dynamic> sale;
  final bool afterCheckout;

  @override
  State<SaleReceiptDialog> createState() => _SaleReceiptDialogState();
}

class _SaleReceiptDialogState extends State<SaleReceiptDialog> {
  final _scope = ApiService.checkoutScope;
  String get _key => 'receipt-printing:$_scope';
  List<String> _printers = [];
  String? _printer;
  int _paper = 80;
  bool _automatic = false;
  bool _loading = true;
  bool _printing = false;
  bool _sent = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _loadPrinters(allowAutomatic: widget.afterCheckout);
  }

  Future<void> _loadPrinters({bool allowAutomatic = false}) async {
    try {
      final saved = jsonDecode(preferences.store[_key] ?? '{}') as Map;
      final response = await ApiService.businessRequest(
        '/api/sales/receipt-printers',
      );
      if (!mounted || _scope != ApiService.checkoutScope) return;
      final printers = List<String>.from(response['printers'] as List);
      final preferred = saved['printer'];
      final fallback = response['default_printer'];
      final savedAvailable = printers.contains(preferred);
      setState(() {
        _printers = printers;
        _paper = saved['paper'] == 58 ? 58 : 80;
        _printer = savedAvailable
            ? preferred as String
            : (printers.contains(fallback) ? fallback as String : null);
        _automatic = savedAvailable && saved['automatic'] == true;
        _loading = false;
        _message = printers.isEmpty
            ? 'الكاشير الرئيسي ما عنده طابعة وصولات متاحة.'
            : saved['automatic'] == true && !savedAvailable
            ? 'طابعة الوصولات المحفوظة غير متاحة. اختار طابعة وأعد تفعيل التلقائية.'
            : null;
      });
      if (allowAutomatic && _automatic) await _print();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _message = 'تعذر جلب الطابعات من الكاشير الرئيسي.';
      });
    }
  }

  void _save() {
    try {
      preferences.store[_key] = jsonEncode({
        'printer': _printer,
        'paper': _paper,
        'automatic': _automatic,
      });
    } catch (_) {
      setState(() => _message = 'تعذر حفظ إعدادات الوصولات على هذا الجهاز.');
    }
  }

  Future<void> _print() async {
    if (_printing ||
        _printer == null ||
        _scope == null ||
        _scope != ApiService.checkoutScope)
      return;
    setState(() {
      _printing = true;
      _sent = false;
      _message = null;
    });
    try {
      await ApiService.businessRequest(
        '/api/sales/${widget.sale['id']}/print-receipt',
        method: 'POST',
        body: {
          'printer_name': _printer,
          'paper_mm': _paper,
          'tz_offset': DateTime.now().timeZoneOffset.inMinutes,
        },
      );
      if (!mounted) return;
      setState(() {
        _sent = true;
        _message = 'تم إرسال الوصل إلى الطابعة.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _message = ApiService.lastError.isNotEmpty
            ? ApiService.lastError
            : 'تعذرت طباعة الوصل. البيع محفوظ.',
      );
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  String _money(Object? value) {
    if (value is! num) return '—';
    final text = value
        .toStringAsFixed(2)
        .replaceFirst(RegExp(r'\.00$|(?<=\.[0-9])0$'), '');
    return '$text د.ع';
  }

  Widget _preview() {
    final sale = widget.sale;
    final gross = sale['total_selling_amount'] as num?;
    final discount = sale['total_discount'] as num?;
    final items = sale['items'] as List? ?? [];
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).dividerColor),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            SystemSettingsService.businessName,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          for (final key in ['business_phone', 'business_address'])
            if (SystemSettingsService.values[key] case final String value)
              if (value.isNotEmpty) Text(value),
          Text('وصل رقم #${sale['id']}'),
          Text('${sale['created_at'] ?? ''}'),
          Text(
            'الكاشير ${sale['cashier_name'] ?? '—'} • الدفع ${sale['payment_method'] ?? '—'}',
          ),
          if (sale['table_name'] case final String table)
            if (table.isNotEmpty)
              Text('${sale['order_type'] == 'game' ? 'المحطة' : 'الطاولة'} $table'),
          const Divider(),
          for (final item in items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      [
                        item['product_name'],
                        if (item['variant_name'] != null) item['variant_name'],
                        '${item['quantity']}${item['is_weight'] == true ? ' غ' : ''}',
                      ].join(' · '),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(_money(item['total_price'])),
                ],
              ),
            ),
          const Divider(),
          Text('المجموع ${_money(gross)}'),
          Text('الخصم ${_money(discount)}'),
          Text(
            'الإجمالي ${_money(gross == null || discount == null ? null : gross - discount)}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('معاينة وصل البيع'),
    scrollable: true,
    content: SizedBox(
      width: 430,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _preview(),
          const SizedBox(height: 16),
          if (_loading) const LinearProgressIndicator(),
          DropdownButtonFormField<String>(
            initialValue: _printer,
            decoration: const InputDecoration(
              labelText: 'طابعة الوصولات على الكاشير الرئيسي',
            ),
            isExpanded: true,
            items: [
              for (final name in _printers)
                DropdownMenuItem(
                  value: name,
                  child: Text(name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: _printing || _printers.isEmpty
                ? null
                : (value) {
                    setState(() => _printer = value);
                    _save();
                  },
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<int>(
            initialValue: _paper,
            decoration: const InputDecoration(labelText: 'عرض الورق'),
            items: [
              for (final size in [58, 80])
                DropdownMenuItem(value: size, child: Text('$size ملم')),
            ],
            onChanged: _printing || _loading
                ? null
                : (value) {
                    setState(() => _paper = value!);
                    _save();
                  },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('طباعة تلقائية للمبيعات الجاية'),
            value: _automatic,
            onChanged: _printer == null || _printing
                ? null
                : (value) {
                    setState(() => _automatic = value);
                    _save();
                  },
          ),
          if (_message case final message?) Text(message),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('إغلاق'),
      ),
      FilledButton.icon(
        onPressed: _printer == null || _printing ? null : _print,
        icon: const Icon(Icons.print_outlined),
        label: Text(
          _printing
              ? 'جاري الإرسال…'
              : (_sent ? 'إعادة الطباعة' : 'طباعة الوصل'),
        ),
      ),
    ],
  );
}
