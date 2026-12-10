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
  Map<String, dynamic> _state = {};
  List<Map<String, dynamic>> _devices = [];
  String? _target;
  String? _error;
  bool _busy = false;
  bool _loaded = false;
  bool _scanned = false;

  @override
  void initState() {
    super.initState();
    _perform(_load);
  }

  @override
  void dispose() {
    _name.dispose();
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
      _loaded = true;
    });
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
        title: const Text('رمز ربط جهاز واحد'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('أدخل الرمز على الكاشير المطلوب ربطه خلال ثلاث دقائق.'),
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
    if (selected == null) return;
    var code = '';
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('ربط بالكاشير الرئيسي'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('بعد الربط سجل الدخول بحساب الكاشير الرئيسي. الأجهزة التابعة لهذا الكاشير تحتاج ربطاً جديداً.'),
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
      await _action('connect', {'id': selected, 'code': code.trim()});
      await _reopenLogin();
    }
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
              onPressed: _busy || _target == null ? null : () => _perform(_connect),
              child: const Text('الاتصال بالكاشير المحدد'),
            ),
          ],
        ],
      ],
    );
  }
}
