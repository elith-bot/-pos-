import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/api_service.dart';
import '../services/permissions_service.dart';
import '../services/session_service.dart';
import 'auth_screen.dart';

class CashierNetworkSettings extends StatefulWidget {
  const CashierNetworkSettings({super.key});

  @override
  State<CashierNetworkSettings> createState() => _CashierNetworkSettingsState();
}

class _CashierNetworkSettingsState extends State<CashierNetworkSettings> {
  static const endpoint = '/api/cashier-link';
  final _name = TextEditingController();
  final _parentUrl = TextEditingController();
  Map<String, dynamic> _state = {};
  List<Map<String, dynamic>> _devices = [];
  String? _target;
  String? _error;
  bool _busy = false;
  bool _loaded = false;
  bool _scanned = false;
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    _perform(_load);
    _refreshTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (mounted && !_busy && _loaded && appPermissions.has('network.host')) {
        _refreshHostState();
      }
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _name.dispose();
    _parentUrl.dispose();
    super.dispose();
  }

  Future<void> _perform(Future<void> Function() task) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await task();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _load() async {
    final data = await ApiService.businessRequest(endpoint);
    if (!mounted) return;
    setState(() {
      _state = data;
      _name.text = (data['name'] as String?) ?? '';
      _parentUrl.text = (data['upstream_url'] as String?) ?? _parentUrl.text;
      _loaded = true;
    });
  }

  Future<void> _refreshHostState() async {
    try {
      final data = await ApiService.businessRequest(endpoint);
      if (mounted) setState(() => _state = {..._state, ...data});
    } catch (_) {}
  }

  Future<Map<String, dynamic>> _action(
    String action, [
    Map<String, dynamic> values = const {},
  ]) => ApiService.businessRequest(
    endpoint,
    method: 'POST',
    body: {'action': action, ...values},
  );

  Future<void> _invite() async {
    final result = await _action('invite');
    if (!mounted) return;
    final code = result['code'] as String;
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('رمز طلب ربط'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('أدخل الرابط والرمز على الجهاز الفرعي خلال ثلاث دقائق، ثم وافق على طلبه من هذه الصفحة.'),
            const SizedBox(height: 12),
            SelectableText(code, textDirection: TextDirection.ltr),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: code));
              if (dialog.mounted) Navigator.pop(dialog);
            },
            child: const Text('نسخ الرمز'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  Future<void> _discover() async {
    final result = await _action('discover');
    if (!mounted) return;
    setState(() {
      _target = null;
      _scanned = true;
      _devices = List<Map<String, dynamic>>.from(result['devices'] as List);
    });
  }

  Future<void> _reopenLogin() async {
    ApiService.authToken = null;
    ApiService.currentUser = null;
    await SessionService.clearSession();
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const AuthScreen()),
      (_) => false,
    );
  }

  Future<void> _connect() async {
    final selected = _target;
    final parentUrl = _parentUrl.text.trim();
    if (selected == null && parentUrl.isEmpty) return;
    var code = '';
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('ربط بالكاشير الرئيسي'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('سيُرسل طلباً للموافقة على هذا الجهاز. بعد قبول الطلب، سجّل الدخول بحساب الكاشير الرئيسي.'),
            const SizedBox(height: 12),
            TextField(
              decoration: const InputDecoration(labelText: 'رمز الربط'),
              textDirection: TextDirection.ltr,
              autocorrect: false,
              onChanged: (value) => code = value,
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('ربط')),
        ],
      ),
    );
    if (accepted == true && mounted) {
      await _action(
        parentUrl.isNotEmpty ? 'connect_url' : 'connect',
        parentUrl.isNotEmpty
            ? {'url': parentUrl, 'code': code.trim()}
            : {'id': selected, 'code': code.trim()},
      );
      final deadline = DateTime.now().add(const Duration(minutes: 3));
      var connected = false;
      while (mounted && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (!mounted) return;
        try {
          final status = await _action('pair_status');
          if (status['state'] == 'approved') {
            connected = true;
            break;
          }
        } catch (error) {
          final message = '$error';
          if (!message.contains('pending')) rethrow;
        }
      }
      if (!connected) throw Exception('انتهت مهلة موافقة الرئيسي. أعد إرسال طلب الربط.');
      await _reopenLogin();
    }
  }

  Future<void> _decideRequest(String requestId, bool approve) async {
    await _action(approve ? 'approve' : 'reject', {'request_id': requestId});
    await _load();
  }

  Future<void> _revokeChild(String id) async {
    await _action('revoke', {'id': id});
    await _load();
  }

  Future<void> _disconnect() async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('فصل الاتصال'),
        content: const Text('هذا الجهاز يرجع لقاعدة بياناته المحلية. سجل دخولك بحساب الجهاز. الأجهزة التابعة تحتاج ربطاً جديداً.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('فصل الاتصال')),
        ],
      ),
    );
    if (accepted == true && mounted) {
      await _action('disconnect');
      await _reopenLogin();
    }
  }

  @override
  Widget build(BuildContext context) {
    final hostAllowed = appPermissions.has('network.host');
    final connectAllowed = appPermissions.has('network.connect');
    final hosting = _state['host'] == true;
    final connected = _state['upstream'] as String?;
    final legacyConnection = _state['legacy_upstream'] == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        if (!_loaded && !_busy)
          TextButton(onPressed: () => _perform(_load), child: const Text('إعادة المحاولة')),
        if (_loaded && hostAllowed) ...[
          TextField(
            controller: _name,
            maxLength: 60,
            enabled: !_busy,
            decoration: const InputDecoration(labelText: 'اسم هذا الكاشير على الشبكة'),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('تفعيل هذا الجهاز ككاشير رئيسي'),
            value: hosting,
            onChanged: _busy ? null : (value) => _perform(() async {
              await _action('host', {'name': _name.text.trim(), 'enabled': value});
              await _load();
            }),
          ),
          if (hosting)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(onPressed: _busy ? null : () => _perform(_invite), child: const Text('إنشاء رمز ربط')),
                TextButton(
                  onPressed: _busy ? null : () => _perform(() async {
                    await _action('host', {'name': _name.text.trim(), 'enabled': true});
                    await _load();
                  }),
                  child: const Text('حفظ اسم الكاشير'),
                ),
              ],
            ),
          if (hosting && (_state['pending_requests'] as List? ?? []).isNotEmpty) ...[
            const Divider(),
            Text('طلبات ربط بانتظار الموافقة', style: Theme.of(context).textTheme.titleSmall),
            for (final request in (_state['pending_requests'] as List).cast<Map<String, dynamic>>())
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(request['name'] as String? ?? 'كاشير فرعي'),
                subtitle: const Text('طلب هذا الجهاز الارتباط بهذا الرئيسي.'),
                trailing: Wrap(spacing: 4, children: [
                  IconButton(tooltip: 'موافقة', onPressed: _busy ? null : () => _perform(() => _decideRequest(request['request_id'] as String, true)), icon: const Icon(Icons.check_circle_outline)),
                  IconButton(tooltip: 'رفض', onPressed: _busy ? null : () => _perform(() => _decideRequest(request['request_id'] as String, false)), icon: const Icon(Icons.cancel_outlined)),
                ]),
              ),
          ],
          if (hosting && (_state['children'] as List? ?? []).isNotEmpty) ...[
            const Divider(),
            Text('الأفرع المرتبطة', style: Theme.of(context).textTheme.titleSmall),
            for (final child in (_state['children'] as List).cast<Map<String, dynamic>>())
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(child['name'] as String? ?? 'كاشير فرعي'),
                trailing: IconButton(tooltip: 'فصل الفرع', onPressed: _busy ? null : () => _perform(() => _revokeChild(child['id'] as String)), icon: const Icon(Icons.link_off)),
              ),
          ],
          if (hosting && _state['listening'] == false)
            const Text('خدمة الربط متوقفة. اضغط حفظ اسم الكاشير لإعادة تشغيلها.'),
        ],
        if (_loaded && connectAllowed) ...[
          if (hostAllowed) const Divider(),
          Text('الاتصال بكاشير رئيسي', style: Theme.of(context).textTheme.titleSmall),
          if (connected != null || legacyConnection) ...[
            Text(connected == null
                ? 'الجهاز متصل بالرئيسي المحدد وقت تجهيز النسخة.'
                : 'الجهاز المرتبط: $connected'),
            OutlinedButton(onPressed: _busy ? null : () => _perform(_disconnect), child: const Text('فصل الاتصال')),
          ],
          TextField(
            controller: _parentUrl,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'رابط الكاشير الرئيسي',
              hintText: 'https://192.168.1.10:42159 أو https://moonpos.com/account/store',
              helperText: 'محلياً استخدم IP الشبكة أو localhost إذا كانا على نفس الجهاز. سحابياً استخدم رابط الحساب والمتجر.',
            ),
            textDirection: TextDirection.ltr,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            onPressed: _busy || _parentUrl.text.trim().isEmpty
                ? null
                : () => _perform(_connect),
            icon: const Icon(Icons.link),
            label: const Text('إرسال طلب ربط'),
          ),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _perform(_discover),
            icon: const Icon(Icons.wifi_find),
            label: const Text('البحث عن الكاشيرات الرئيسية'),
          ),
          if (_scanned && _devices.isEmpty)
            const Text('لم يتم العثور على كاشير رئيسي على الشبكة.'),
          if (_devices.isNotEmpty) ...[
            DropdownButtonFormField<String>(
              key: ValueKey(_devices),
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'اختر الكاشير الرئيسي'),
              items: [
                for (final device in _devices)
                  DropdownMenuItem(value: device['id'] as String, child: Text('${device['name']} • ${device['address']}')),
              ],
              onChanged: _busy ? null : (value) => setState(() => _target = value),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _busy || _target == null ? null : () {
                _parentUrl.clear();
                _perform(_connect);
              },
              child: const Text('إرسال طلب ربط بالكاشير المحدد'),
            ),
          ],
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('السماح بحفظ البيع عند انقطاع الاتصال'),
            subtitle: const Text('المبيعات تبقى بانتظار تأكيد الرئيسي؛ تُرسل تلقائياً بعد رجوع الاتصال.'),
            value: _state['offline_sales'] == true,
            onChanged: _busy ? null : (enabled) => _perform(() async {
              await _action('offline_sales', {'enabled': enabled});
              await _load();
            }),
          ),
        ],
      ],
    );
  }
}
