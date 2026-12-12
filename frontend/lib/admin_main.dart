import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'admin_environment.dart';

void main() => runApp(const VendorAdmin());

class VendorAdmin extends StatefulWidget {
  const VendorAdmin({super.key});
  @override
  State<VendorAdmin> createState() => _VendorAdminState();
}

class _VendorAdminState extends State<VendorAdmin> {
  final client = http.Client();
  final username = TextEditingController();
  final password = TextEditingController();
  final requestCode = TextEditingController();
  List<Map<String, dynamic>> customers = [];
  List<Map<String, dynamic>> pending = [];
  List<String> versions = [];
  Map<String, dynamic> activity = {};
  bool relayReady = false;
  bool lanReady = false;
  bool loadingPending = false;
  Timer? pendingTimer;
  bool authenticated = false;
  bool passwordLogin = adminSession.isEmpty;
  bool busy = false;
  bool showArchived = false;
  bool reuse = true;
  String? error;
  String? license;
  String? result;
  ({String id, String filename})? installerDownload;
  int section = 0;

  @override
  void initState() {
    super.initState();
    if (adminSession.isNotEmpty) {
      unawaited(run(load));
    } else if (adminUrl.isNotEmpty) {
      unawaited(run(checkLogin));
    }
    pendingTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (authenticated && section == 1 && !busy) unawaited(refreshPending());
    });
  }

  @override
  void dispose() {
    pendingTimer?.cancel();
    client.close();
    username.dispose();
    password.dispose();
    requestCode.dispose();
    super.dispose();
  }

  Future<Map<String, dynamic>> api(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    if (adminUrl.isEmpty) {
      throw const FormatException('افتح لوحة الأدمن من ملف التشغيل.');
    }
    final req = http.Request(method, Uri.parse('$adminUrl/admin-api/$path'));
    if (!passwordLogin) {
      final token = adminSession.isNotEmpty
          ? adminSession
          : password.text.trim();
      req.headers['Authorization'] = 'Bearer $token';
    }
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.bodyBytes = utf8.encode(jsonEncode(body));
    }
    final response = await client
        .send(req)
        .then(http.Response.fromStream)
        .timeout(const Duration(minutes: 25));
    final data =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    if (response.statusCode >= 400) {
      if (response.statusCode == 401 &&
          authenticated &&
          passwordLogin &&
          mounted) {
        clearLogin();
      }
      throw FormatException('${data['message'] ?? 'تعذر إكمال العملية.'}');
    }
    return data;
  }

  Future<void> checkLogin() async {
    final mode = await api('login-mode');
    if (!mounted) return;
    setState(() => passwordLogin = mode['password_login'] == true);
    if (passwordLogin && mode['signed_in'] == true) await load();
  }

  Future<void> signIn() async {
    if (passwordLogin) {
      await api(
        'login',
        method: 'POST',
        body: {'username': username.text.trim(), 'password': password.text},
      );
      if (!mounted) return;
      password.clear();
    }
    await load();
  }

  void clearLogin() {
    requestCode.clear();
    setState(() {
      authenticated = false;
      customers = [];
      pending = [];
      result = null;
      installerDownload = null;
      license = null;
      section = 0;
    });
  }

  Future<void> signOut() async {
    await api('logout', method: 'POST', body: {});
    if (mounted) clearLogin();
  }

  Future<void> run(Future<void> Function() operation) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await operation();
    } catch (e) {
      if (mounted)
        setState(
          () => error = e is FormatException
              ? e.message
              : 'تعذر الاتصال بلوحة الأدمن أو إكمال الطلب.',
        );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> load() async {
    final data = await api('customers');
    if (!mounted) return;
    setState(() {
      authenticated = true;
      customers = List<Map<String, dynamic>>.from(data['customers'] as List);
      versions = List<String>.from(data['versions'] as List);
      activity = Map<String, dynamic>.from(data['activity'] as Map? ?? {});
      relayReady = data['online'] == true;
    });
  }

  Future<void> loadPending() async {
    final data = await api('pending');
    if (mounted)
      setState(() {
        pending = List<Map<String, dynamic>>.from(data['requests'] as List);
        lanReady = data['lan'] == true;
      });
  }

  Future<void> refreshPending() async {
    if (loadingPending) return;
    loadingPending = true;
    try {
      await loadPending();
    } catch (_) {
      // The explicit refresh reports errors; background polling leaves the last list visible.
    } finally {
      loadingPending = false;
    }
  }

  Future<void> customerForm(
    BuildContext context, [
    Map<String, dynamic>? item,
  ]) async {
    final data = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => CustomerForm(
        item: item,
        onlineAvailable: relayReady,
        activity: activity,
        onKeyBackup: backupSigningKey,
        onSave: (data) async {
          if (item == null) {
            await api('customers', method: 'POST', body: data);
          } else {
            await api('customers/${item['id']}', method: 'PUT', body: data);
          }
        },
      ),
    );
    if (data == null || !mounted) return;
    await run(load);
  }

  Future<void> backupSigningKey(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (_) => KeyBackupDialog(
        save: (password) async {
          final data = await api(
            'key-backup',
            method: 'POST',
            body: {'password': password},
          );
          return saveKeyBackup(data['pem'] as String);
        },
      ),
    );
  }

  Future<void> export(BuildContext context, Map<String, dynamic> item) async {
    if (versions.isEmpty) return;
    var selected = versions.first;
    final version = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('إصدار ملف التنصيب'),
        content: DropdownButtonFormField<String>(
          initialValue: selected,
          isExpanded: true,
          items: [
            for (final version in versions)
              DropdownMenuItem(
                value: version,
                child: Text(
                  version == versions.first ? '$version (الأحدث)' : version,
                ),
              ),
          ],
          onChanged: (value) => selected = value!,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, selected),
            child: const Text('تصدير'),
          ),
        ],
      ),
    );
    if (version == null || !mounted) return;
    await run(() async {
      setState(() => installerDownload = null);
      final data = await api(
        'customers/${item['id']}/export',
        method: 'POST',
        body: {'version': version},
      );
      if (!mounted) return;
      setState(() {
        if (data['download_id'] case final String id) {
          final filename = data['filename'] as String;
          installerDownload = (id: id, filename: filename);
          result = null;
        } else {
          result = 'ملف التنصيب على جهاز الأدمن\n${data['file']}';
        }
      });
    });
  }

  Future<void> archive(Map<String, dynamic> item) => run(() async {
    await api(
      'customers/${item['id']}/archive',
      method: 'POST',
      body: {'archived': item['archived'] != true},
    );
    await load();
  });

  Future<void> issue({Map<String, dynamic>? item}) => run(() async {
    final data = await api(
      'activation',
      method: 'POST',
      body: {
        'request': item?['request'] ?? requestCode.text.trim(),
        'reuse': reuse,
        'online': item != null && item['source'] != 'lan',
        if (item?['source'] == 'lan') 'local_id': item!['id'],
      },
    );
    if (!mounted) return;
    setState(() {
      license = item == null ? data['token'] as String : null;
      result = item == null ? null : 'تم إرسال التفعيل إلى جهاز الزبون.';
    });
    if (item != null) await loadPending();
  });

  Widget customersPage(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton.icon(
            onPressed: busy ? null : () => customerForm(context),
            icon: const Icon(Icons.person_add_alt),
            label: const Text('زبون جديد'),
          ),
          OutlinedButton.icon(
            onPressed: busy ? null : () => run(load),
            icon: const Icon(Icons.refresh),
            label: const Text('تحديث'),
          ),
          FilterChip(
            label: const Text('عرض المؤرشفين'),
            selected: showArchived,
            onSelected: busy
                ? null
                : (value) => setState(() => showArchived = value),
          ),
        ],
      ),
      const SizedBox(height: 16),
      for (final item in customers.where(
        (item) => showArchived || item['archived'] != true,
      ))
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${item['profile']['customer_name'] ?? item['profile']['name']}',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                Text(
                  '${item['profile']['name']} · ${item['profile']['phone'] ?? ''}',
                ),
                for (final key in ['address', 'email', 'subscription', 'notes'])
                  if ('${item['profile'][key] ?? ''}'.isNotEmpty)
                    Text('${item['profile'][key]}'),
                Text('المالك ${item['owner_name']} · ${item['owner_phone']}'),
                if (item['archived'] == true) const Text('مؤرشف'),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (item['archived'] != true) ...[
                      OutlinedButton(
                        onPressed: busy
                            ? null
                            : () => customerForm(context, item),
                        child: const Text('تعديل'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: busy || versions.isEmpty
                            ? null
                            : () => export(context, item),
                        icon: const Icon(Icons.archive_outlined),
                        label: const Text('تصدير EXE'),
                      ),
                    ],
                    TextButton(
                      onPressed: busy ? null : () => archive(item),
                      child: Text(
                        item['archived'] == true ? 'استعادة' : 'أرشفة',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
    ],
  );

  Widget activationPage() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        controller: requestCode,
        maxLines: 3,
        textDirection: TextDirection.ltr,
        decoration: const InputDecoration(
          labelText: 'كود طلب التفعيل الأوفلاين',
        ),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: reuse,
        title: const Text('إعادة استخدام رمز صالح لنفس الجهاز'),
        subtitle: const Text('أطفئ الخيار لإصدار رمز جديد.'),
        onChanged: busy ? null : (v) => setState(() => reuse = v),
      ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: FilledButton(
          onPressed: busy ? null : () => issue(),
          child: const Text('إصدار رمز أوفلاين'),
        ),
      ),
      if (license != null) ...[
        SelectableText(license!, textDirection: TextDirection.ltr),
        TextButton(
          onPressed: () => Clipboard.setData(ClipboardData(text: license!)),
          child: const Text('نسخ الرمز'),
        ),
      ],
      const Divider(height: 44),
      ...[
        OutlinedButton.icon(
          onPressed: busy ? null : () => run(loadPending),
          icon: const Icon(Icons.refresh),
          label: const Text('تحديث طلبات التفعيل'),
        ),
        Text(
          lanReady
              ? 'خدمة الشبكة المحلية جاهزة'
              : 'خدمة الشبكة المحلية غير متاحة حالياً',
        ),
        for (final item in pending)
          Card(
            child: ListTile(
              title: Text('${item['customer']}'),
              subtitle: Text(
                item['source'] == 'lan'
                    ? 'الشبكة المحلية • معرّف الجهاز ${item['fingerprint']}'
                    : 'الإنترنت • ${item['created_at']}',
              ),
              trailing: FilledButton(
                onPressed: busy ? null : () => issue(item: item),
                child: const Text('موافقة'),
              ),
            ),
          ),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'إدارة الكاشير',
    theme: ThemeData(
      colorSchemeSeed: const Color(0xff006773),
      fontFamily: 'NotoSansArabic',
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
      ),
    ),
    builder: (context, child) =>
        Directionality(textDirection: TextDirection.rtl, child: child!),
    home: Builder(
      builder: (context) => Scaffold(
        appBar: AppBar(
          title: const Text('إدارة الكاشير'),
          actions: [
            if (authenticated && passwordLogin)
              TextButton(
                onPressed: busy ? null : () => run(signOut),
                child: const Text('تسجيل الخروج'),
              ),
          ],
        ),
        body: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (busy) const LinearProgressIndicator(),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                if (result != null) ...[
                  SelectableText(result!),
                  const SizedBox(height: 12),
                ],
                if (installerDownload case final installer?) ...[
                  SelectableText(installer.filename),
                  TextButton.icon(
                    onPressed: busy
                        ? null
                        : () => run(
                            () => downloadInstaller(
                              installer.id,
                              installer.filename,
                              passwordLogin ? '' : password.text.trim(),
                            ),
                          ),
                    icon: const Icon(Icons.download),
                    label: const Text('تنزيل ملف التنصيب'),
                  ),
                  const SizedBox(height: 12),
                ],
                if (!authenticated) ...[
                  if (passwordLogin) ...[
                    TextField(
                      controller: username,
                      enabled: !busy,
                      textInputAction: TextInputAction.next,
                      autofillHints: const [AutofillHints.username],
                      decoration: const InputDecoration(
                        labelText: 'اسم المستخدم',
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  TextField(
                    controller: password,
                    enabled: !busy,
                    obscureText: true,
                    autofillHints: passwordLogin
                        ? const [AutofillHints.password]
                        : null,
                    decoration: InputDecoration(
                      labelText: passwordLogin
                          ? 'كلمة المرور'
                          : 'رمز دخول لوحة الأدمن',
                    ),
                    onSubmitted: (_) => run(signIn),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: busy ? null : () => run(signIn),
                    child: const Text('دخول'),
                  ),
                ] else ...[
                  SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(
                        value: 0,
                        icon: Icon(Icons.people_outline),
                        label: Text('الزبائن'),
                      ),
                      ButtonSegment(
                        value: 1,
                        icon: Icon(Icons.verified_user_outlined),
                        label: Text('التفعيل'),
                      ),
                    ],
                    selected: {section},
                    onSelectionChanged: (value) {
                      setState(() => section = value.first);
                      if (section == 1) unawaited(refreshPending());
                    },
                  ),
                  const SizedBox(height: 24),
                  if (section == 0)
                    customersPage(context)
                  else
                    activationPage(),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class CustomerForm extends StatefulWidget {
  const CustomerForm({
    super.key,
    this.item,
    required this.onlineAvailable,
    this.activity = const {},
    this.onKeyBackup,
    this.onSave,
  });
  final Map<String, dynamic>? item;
  final bool onlineAvailable;
  final Map<String, dynamic> activity;
  final Future<void> Function(BuildContext)? onKeyBackup;
  final Future<void> Function(Map<String, dynamic>)? onSave;
  @override
  State<CustomerForm> createState() => _CustomerFormState();
}

class _CustomerFormState extends State<CustomerForm> {
  final form = GlobalKey<FormState>();
  final values = <String, String>{};
  bool online = false;
  bool saving = false;
  String? saveError;
  late String preset;
  late bool kitchenEnabled;
  late Map<String, bool> tabs;
  late List<Map<String, dynamic>> presets;
  late List<Map<String, dynamic>> roles;
  String? selectedRole;

  static final phoneFormatting = RegExp(
    r'[\s().\-\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]',
  );
  static final phonePattern = RegExp(r'^\+?[0-9]{7,20}$');

  String? validateOwnerPhone(String value) {
    const digits = '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹';
    final phone = value
        .replaceAll(phoneFormatting, '')
        .replaceAllMapped(
          RegExp('[$digits]'),
          (match) => '${digits.indexOf(match[0]!) % 10}',
        );
    return phonePattern.hasMatch(phone) ? null : 'أدخل من 7 إلى 20 رقماً';
  }

  Future<void> save() async {
    if (saving) return;
    final invalid = form.currentState!.validateGranularly();
    if (invalid.isNotEmpty) {
      final field = invalid.first;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (field.mounted)
          Scrollable.ensureVisible(field.context, alignment: 0.25);
      });
      return;
    }
    form.currentState!.save();
    final data = <String, dynamic>{
      ...values,
      'preset': preset,
      'session_hours': int.parse(values['session_hours']!),
      if (tabs.isNotEmpty) 'tabs': tabs,
      'kitchen_enabled': kitchenEnabled,
      if (roles.isNotEmpty) 'roles': roles,
      'online': online,
    };
    setState(() {
      saving = true;
      saveError = null;
    });
    try {
      await widget.onSave?.call(data);
    } catch (error) {
      if (mounted)
        setState(() {
          saving = false;
          saveError = error is FormatException
              ? error.message
              : 'تعذّر حفظ بيانات الزبون. حاول مرة ثانية.';
        });
      return;
    }
    if (mounted) Navigator.pop(context, data);
  }

  @override
  void initState() {
    super.initState();
    final settings = widget.item?['settings'] as Map? ?? {};
    presets = List<Map<String, dynamic>>.from(
      widget.activity['presets'] as List? ?? [],
    );
    preset = settings['business_type'] as String? ?? 'supermarket';
    kitchenEnabled = widget.item == null
        ? preset == 'restaurant'
        : settings['kitchen_enabled'] == true;
    tabs = Map<String, bool>.from(
      settings['tabs'] as Map? ?? presetTabs(preset),
    );
    roles = List<Map<String, dynamic>>.from(
      widget.item?['roles'] as List? ?? widget.activity['roles'] as List? ?? [],
    );
    selectedRole = roles.firstOrNull?['id'] as String?;
  }

  Map presetTabs(String id) =>
      presets.where((entry) => entry['id'] == id).firstOrNull?['tabs']
          as Map? ??
      {};

  Future<void> editRole({Map<String, dynamic>? role}) async {
    final updated = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => RoleEditor(
        role: role,
        otherNames: {
          for (final item in roles)
            if (item['id'] != role?['id']) item['name'] as String,
        },
        groups: List<Map<String, dynamic>>.from(
          widget.activity['role_groups'] as List,
        ),
      ),
    );
    if (!mounted || updated == null) return;
    setState(() {
      if (role == null) {
        final random = Random.secure();
        final hex = List.generate(
          6,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
        updated['id'] = 'role_$hex';
        roles.add(updated);
      } else {
        roles[roles.indexOf(role)] = updated;
      }
      selectedRole = updated['id'] as String;
    });
  }

  Widget activityOptions() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('التبويبات المفعّلة'),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final item in widget.activity['tabs'] as List? ?? [])
            FilterChip(
              label: Text(item['label'] as String),
              selected: tabs[item['id']] == true,
              onSelected: item['id'] == 'tables' && tabs['sales'] == false
                  ? null
                  : (checked) => setState(() {
                      tabs[item['id'] as String] = checked;
                      if (item['id'] == 'sales' && !checked)
                        tabs['tables'] = false;
                    }),
            ),
        ],
      ),
      const SizedBox(height: 12),
      if (tabs['inventory'] == true)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('إظهار قسم المطبخ'),
          value: kitchenEnabled,
          onChanged: (value) => setState(() => kitchenEnabled = value),
        ),
      if (roles.isNotEmpty)
        InputDecorator(
          decoration: const InputDecoration(labelText: 'الدور'),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: selectedRole,
              isExpanded: true,
              isDense: true,
              items: [
                for (final role in roles)
                  DropdownMenuItem(
                    value: role['id'] as String,
                    child: Text(role['name'] as String),
                  ),
              ],
              onChanged: (value) => setState(() => selectedRole = value),
            ),
          ),
        ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        children: [
          if (selectedRole != null)
            OutlinedButton(
              onPressed: () => editRole(
                role: roles.firstWhere((item) => item['id'] == selectedRole),
              ),
              child: const Text('تعديل صلاحيات الدور'),
            ),
          if (widget.activity.containsKey('role_groups'))
            OutlinedButton(
              onPressed: () => editRole(),
              child: const Text('إضافة دور'),
            ),
          if (widget.onKeyBackup != null)
            TextButton(
              onPressed: () => widget.onKeyBackup!(context),
              child: const Text('نسخة احتياطية للمفتاح'),
            ),
        ],
      ),
    ],
  );

  Widget field(
    String key,
    String label, {
    bool required = false,
    bool secret = false,
    String? initial,
    bool readOnly = false,
    TextInputType? keyboardType,
    String? Function(String)? validate,
  }) => TextFormField(
    initialValue: initial ?? widget.item?['profile'][key]?.toString(),
    readOnly: readOnly,
    obscureText: secret,
    keyboardType: keyboardType,
    textDirection: keyboardType == TextInputType.phone
        ? TextDirection.ltr
        : null,
    decoration: InputDecoration(labelText: label, errorMaxLines: 3),
    validator: (value) => required && (value == null || value.trim().isEmpty)
        ? 'مطلوب'
        : validate?.call(value ?? ''),
    onSaved: (value) => values[key] = value ?? '',
  );

  Widget section(
    String title,
    double fieldWidth,
    List<Widget> fields, {
    Widget? footer,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final child in fields)
                  SizedBox(width: fieldWidth, child: child),
              ],
            ),
            if (footer != null) ...[const SizedBox(height: 12), footer],
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    const horizontalInset = 16.0;
    const contentPadding = 24.0;
    final width =
        (MediaQuery.sizeOf(context).width -
                2 * (horizontalInset + contentPadding))
            .clamp(0.0, 680.0)
            .toDouble();
    final innerWidth = (width - 24).clamp(0.0, width).toDouble();
    final fieldWidth = width >= 570 ? (innerWidth - 12) / 2 : innerWidth;
    final creating = widget.item == null;
    final dialog = AlertDialog(
      insetPadding: const EdgeInsets.symmetric(
        horizontal: horizontalInset,
        vertical: 24,
      ),
      contentPadding: const EdgeInsets.fromLTRB(
        contentPadding,
        16,
        contentPadding,
        0,
      ),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.item == null ? 'زبون جديد' : 'تعديل بيانات الزبون'),
          if (saveError case final message?)
            Text(
              message,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
        ],
      ),
      content: SizedBox(
        width: width,
        child: AbsorbPointer(
          absorbing: saving,
          child: SingleChildScrollView(
            child: Form(
              key: form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  section('معلومات الزبون', fieldWidth, [
                    field('customer_name', 'اسم الزبون', required: true),
                    field('phone', 'الهاتف'),
                    field('address', 'العنوان'),
                    field('notes', 'الملاحظات'),
                    field('email', 'البريد الإلكتروني'),
                    field('subscription', 'الاشتراك'),
                  ]),
                  if (creating)
                    section(
                      'معلومات المالك والأدمن — الحساب الأول',
                      fieldWidth,
                      [
                        field('owner_name', 'اسم المالك', required: true),
                        field(
                          'owner_phone',
                          'هاتف المالك لتسجيل الدخول',
                          required: true,
                          keyboardType: TextInputType.phone,
                          validate: validateOwnerPhone,
                        ),
                        field(
                          'password',
                          'كلمة مرور المالك',
                          required: true,
                          secret: true,
                          validate: (password) => password.runes.length < 8
                              ? 'أدخل 8 أحرف على الأقل'
                              : null,
                        ),
                      ],
                    ),
                  section(
                    'معلومات الكاشير وإعداداته الافتراضية',
                    fieldWidth,
                    [
                      field('name', 'اسم النشاط', required: true),
                      field(
                        'vendor_name',
                        'اسم شركتنا',
                        initial:
                            widget.item?['vendor_name'] as String? ?? 'moon',
                        readOnly: !creating,
                      ),
                      if (presets.isNotEmpty)
                        DropdownButtonFormField<String>(
                          isExpanded: true,
                          initialValue: preset,
                          decoration: const InputDecoration(
                            labelText: 'نوع النشاط الافتراضي',
                          ),
                          items: [
                            for (final item in presets)
                              DropdownMenuItem(
                                value: item['id'] as String,
                                child: Text(
                                  item['label'] as String,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (value) => setState(() {
                            preset = value!;
                            tabs = Map<String, bool>.from(presetTabs(preset));
                            kitchenEnabled = preset == 'restaurant';
                          }),
                        ),
                      TextFormField(
                        initialValue:
                            '${widget.item?['settings']?['session_hours'] ?? 24}',
                        decoration: const InputDecoration(
                          labelText: 'مدة تسجيل الدخول (بالساعات)',
                        ),
                        keyboardType: TextInputType.number,
                        validator: (value) {
                          final hours = int.tryParse(value?.trim() ?? '');
                          return hours != null && hours >= 1 && hours <= 72
                              ? null
                              : 'أدخل مدة من 1 إلى 72 ساعة';
                        },
                        onSaved: (value) =>
                            values['session_hours'] = value!.trim(),
                      ),
                    ],
                    footer: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'بعد هذه المدة يحتاج الموظف تسجيل الدخول مجدداً. لا تؤثر على الدوام أو ترخيص النسخة.',
                        ),
                        const SizedBox(height: 12),
                        activityOptions(),
                      ],
                    ),
                  ),
                  if (creating && widget.onlineAvailable)
                    section('التفعيل', innerWidth, [
                      SwitchListTile(
                        title: const Text('تفعيل أونلاين'),
                        value: online,
                        onChanged: (value) => setState(() => online = value),
                      ),
                    ]),
                ],
              ),
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: saving ? null : () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: saving ? null : save,
          child: Text(saving ? 'جارٍ الحفظ…' : 'حفظ'),
        ),
      ],
    );
    return PopScope(canPop: !saving, child: dialog);
  }
}

class RoleEditor extends StatefulWidget {
  const RoleEditor({
    super.key,
    this.role,
    required this.otherNames,
    required this.groups,
  });
  final Map<String, dynamic>? role;
  final Set<String> otherNames;
  final List<Map<String, dynamic>> groups;

  @override
  State<RoleEditor> createState() => _RoleEditorState();
}

class _RoleEditorState extends State<RoleEditor> {
  final form = GlobalKey<FormState>();
  late String name = widget.role?['name'] as String? ?? '';
  late final permissions = Set<String>.from(
    widget.role?['permissions'] as List? ?? [],
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.role == null ? 'إضافة دور' : 'تعديل صلاحيات الدور'),
    scrollable: true,
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
    content: SizedBox(
      width: 520,
      child: Form(
        key: form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFormField(
              initialValue: name,
              decoration: const InputDecoration(labelText: 'اسم الدور'),
              onChanged: (value) => name = value,
              validator: (_) {
                if (name.trim().isEmpty || name.trim().length > 80)
                  return 'أدخل اسم الدور (حد أقصى 80 حرفاً)';
                if (widget.otherNames.contains(name.trim()))
                  return 'اسم الدور موجود مسبقاً';
                return null;
              },
            ),
            for (final group in widget.groups) ...[
              const SizedBox(height: 16),
              Text(
                group['label'] as String,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              for (final permission
                  in (group['permissions'] as Map<String, dynamic>).entries)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(permission.value as String),
                  value: permissions.contains(permission.key),
                  onChanged: (checked) => setState(() {
                    if (checked == true) {
                      permissions.add(permission.key);
                    } else {
                      permissions.remove(permission.key);
                    }
                  }),
                ),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('إلغاء'),
      ),
      FilledButton(
        onPressed: () {
          if (!form.currentState!.validate()) return;
          Navigator.pop(context, <String, dynamic>{
            'id': widget.role?['id'],
            'name': name.trim(),
            'permissions': permissions.toList(),
          });
        },
        child: const Text('حفظ الدور'),
      ),
    ],
  );
}

class KeyBackupDialog extends StatefulWidget {
  const KeyBackupDialog({super.key, required this.save});
  final Future<bool> Function(String) save;

  @override
  State<KeyBackupDialog> createState() => _KeyBackupDialogState();
}

class _KeyBackupDialogState extends State<KeyBackupDialog> {
  String password = '';
  String? message;
  bool busy = false;

  Future<void> save() async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final saved = await widget.save(password);
      if (mounted && saved) {
        Navigator.pop(context);
        return;
      }
    } catch (error) {
      if (mounted)
        setState(
          () => message = error is FormatException
              ? error.message
              : 'تعذر حفظ النسخة الاحتياطية.',
        );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('نسخة احتياطية للمفتاح'),
    scrollable: true,
    content: SizedBox(
      width: 380,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'احفظ النسخة وكلمة مرورها بمكان آمن لاستخدامها عند نقل الأدمن.',
          ),
          const SizedBox(height: 12),
          TextField(
            enabled: !busy,
            obscureText: true,
            maxLength: 1024,
            decoration: const InputDecoration(
              labelText: 'كلمة المرور (12 حرفاً على الأقل)',
              counterText: '',
            ),
            onChanged: (value) => setState(() => password = value),
          ),
          if (message != null) Text(message!),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('إلغاء'),
      ),
      FilledButton(
        onPressed: busy || password.length < 12 ? null : save,
        child: const Text('حفظ النسخة'),
      ),
    ],
  );
}
