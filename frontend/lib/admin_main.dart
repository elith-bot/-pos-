import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'admin_environment.dart';
import 'services/store_link_launcher.dart';
import 'widgets/branding_editor.dart';

void main() {
  if (Uri.base.path == '/admin' || Uri.base.path == '/admin/') {
    runApp(const CloudPlatformAdmin());
  } else {
    runApp(const VendorAdmin());
  }
}

const _platformNames = {
  'windows': 'Windows',
  'macos': 'macOS',
  'linux': 'Linux',
  'android': 'Android',
  'ios': 'iOS',
  'web': 'Web (Flutter)',
};

class VendorAdmin extends StatefulWidget {
  const VendorAdmin({super.key});
  @override
  State<VendorAdmin> createState() => _VendorAdminState();
}

class _VendorAdminState extends State<VendorAdmin> {
  final client = http.Client();
  final username = TextEditingController();
  final password = TextEditingController();
  final openCustomers = <String>{};
  final exportDetails = <String, Map<String, dynamic>>{};
  final activationNotices = <String, String>{};
  final licenses = <String, String>{};
  List<Map<String, dynamic>> customers = [];
  List<Map<String, dynamic>> pending = [];
  List<String> versions = [];
  Map<String, dynamic> activity = {};
  Map<String, dynamic> exportPlatforms = {};
  bool relayReady = false;
  bool loadingPending = false;
  bool loadingExports = false;
  bool customerExports = false;
  Timer? pendingTimer;
  Timer? exportTimer;
  bool authenticated = false;
  bool passwordLogin = adminSession.isEmpty;
  bool busy = false;
  bool showArchived = false;
  String? error;

  @override
  void initState() {
    super.initState();
    if (adminSession.isNotEmpty) {
      unawaited(run(load));
    } else if (adminUrl.isNotEmpty) {
      unawaited(run(checkLogin));
    }
    pendingTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (authenticated) unawaited(refreshPending());
    });
    exportTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (authenticated && customerExports && openCustomers.isNotEmpty) {
        unawaited(refreshExports());
      }
    });
  }

  @override
  void dispose() {
    pendingTimer?.cancel();
    exportTimer?.cancel();
    client.close();
    username.dispose();
    password.dispose();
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
    setState(() {
      authenticated = false;
      customers = [];
      pending = [];
      openCustomers.clear();
      exportDetails.clear();
      licenses.clear();
      activationNotices.clear();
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
      customerExports = data['customer_exports'] == true;
      exportPlatforms = Map<String, dynamic>.from(
        data['export_platforms'] as Map? ?? {},
      );
    });
    await refreshPending();
  }

  Future<void> loadPending() async {
    final data = await api('pending');
    if (mounted && authenticated)
      setState(() {
        pending = List<Map<String, dynamic>>.from(data['requests'] as List);
      });
  }

  Future<void> loadExports(String identity) async {
    final data = await api('customers/$identity/exports');
    if (mounted && authenticated) {
      setState(() => exportDetails[identity] = data);
    }
  }

  Future<void> refreshExports() async {
    if (loadingExports) return;
    loadingExports = true;
    try {
      await Future.wait(openCustomers.toList().map(loadExports));
    } catch (_) {
      // Keep the last reported build state until the server is available.
    } finally {
      loadingExports = false;
    }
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
    String serverUrl = '';
    var platforms = <String>{};
    Map availability() =>
        exportPlatforms[selected] as Map? ?? {'windows': null};
    if (availability().containsKey('windows') &&
        availability()['windows'] == null) {
      platforms.add('windows');
    }
    final choice =
        await showDialog<
          ({String version, List<String> platforms, String serverUrl})
        >(
          context: context,
          builder: (dialogContext) => StatefulBuilder(
            builder: (context, update) {
              final available = availability();
              final needsAddress = platforms.any(
                (id) => id != 'windows' && id != 'web',
              );
              return AlertDialog(
                title: const Text('تصدير نسخ الزبون'),
                scrollable: true,
                content: SizedBox(
                  width: 430,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DropdownButtonFormField<String>(
                        initialValue: selected,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'الإصدار'),
                        items: [
                          for (final version in versions)
                            DropdownMenuItem(
                              value: version,
                              child: Text(version),
                            ),
                        ],
                        onChanged: (value) => update(() {
                          selected = value!;
                          platforms = platforms
                              .where(
                                (id) =>
                                    availability().containsKey(id) &&
                                    availability()[id] == null,
                              )
                              .toSet();
                        }),
                      ),
                      for (final entry in _platformNames.entries)
                        if (available.containsKey(entry.key))
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            value: platforms.contains(entry.key),
                            title: Text(entry.value),
                            subtitle: available[entry.key] != null
                                ? Text('${available[entry.key]}')
                                : entry.key == 'android'
                                ? const Text('APK للتثبيت التجريبي')
                                : null,
                            onChanged: available[entry.key] != null
                                ? null
                                : (checked) => update(() {
                                    if (checked == true) {
                                      platforms.add(entry.key);
                                    } else {
                                      platforms.remove(entry.key);
                                    }
                                  }),
                          ),
                      if (platforms.any((id) => id != 'windows'))
                        TextFormField(
                          initialValue: serverUrl,
                          textDirection: TextDirection.ltr,
                          keyboardType: TextInputType.url,
                          decoration: InputDecoration(
                            labelText: 'عنوان باك إند الكاشير',
                            hintText: 'http://192.168.1.10:5000',
                            helperText: needsAddress
                                ? 'مطلوب لتطبيقات الأجهزة.'
                                : 'خليه فارغ إذا الويب والباك إند على نفس العنوان.',
                            helperMaxLines: 2,
                          ),
                          onChanged: (value) => update(() => serverUrl = value),
                        ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: const Text('إلغاء'),
                  ),
                  FilledButton(
                    onPressed:
                        platforms.isEmpty ||
                            (needsAddress && serverUrl.trim().isEmpty)
                        ? null
                        : () => Navigator.pop(dialogContext, (
                            version: selected,
                            platforms: _platformNames.keys
                                .where(platforms.contains)
                                .toList(),
                            serverUrl: serverUrl.trim(),
                          )),
                    child: const Text('تصدير'),
                  ),
                ],
              );
            },
          ),
        );
    if (choice == null || !mounted) return;
    await run(() async {
      await api(
        'customers/${item['id']}/export',
        method: 'POST',
        body: {
          'version': choice.version,
          'background': true,
          if (exportPlatforms.isNotEmpty) ...{
            'platforms': choice.platforms,
            'server_url': choice.serverUrl,
          },
        },
      );
      await loadExports(item['id'] as String);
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

  Future<void> issue(
    String identity, {
    Map<String, dynamic>? item,
    String? code,
    bool reuse = true,
  }) => run(() async {
    final data = await api(
      'activation',
      method: 'POST',
      body: {
        'customer_id': identity,
        'request': item?['request'] ?? code,
        'reuse': reuse,
        'online': item != null && item['source'] != 'lan',
        if (item?['source'] == 'lan') 'local_id': item!['id'],
      },
    );
    if (!mounted) return;
    setState(() {
      if (item == null) {
        licenses[identity] = data['token'] as String;
      } else {
        activationNotices[identity] = 'تم إرسال التفعيل إلى جهاز الزبون.';
      }
    });
    if (item != null) await loadPending();
  });

  Future<void> offlineActivation(BuildContext context, String identity) async {
    var code = '';
    var reuse = true;
    final choice = await showDialog<({String code, bool reuse})>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('تفعيل يدوي'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                maxLines: 3,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(labelText: 'كود طلب التفعيل'),
                onChanged: (value) => update(() => code = value.trim()),
              ),
              SwitchListTile(
                value: reuse,
                title: const Text('إعادة استخدام رمز صالح لنفس الجهاز'),
                onChanged: (value) => update(() => reuse = value),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: code.isEmpty
                  ? null
                  : () => Navigator.pop(dialogContext, (
                      code: code,
                      reuse: reuse,
                    )),
              child: const Text('إصدار رمز'),
            ),
          ],
        ),
      ),
    );
    if (choice != null && mounted)
      await issue(identity, code: choice.code, reuse: choice.reuse);
  }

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
      if (customers.isEmpty) const Text('ماكو زبائن بعد.'),
      for (final item in customers.where(
        (item) => showArchived || item['archived'] != true,
      ))
        customerCard(context, item),
    ],
  );

  Widget customerCard(BuildContext context, Map<String, dynamic> item) {
    final identity = item['id'] as String;
    final archived = item['archived'] == true;
    final requests = pending
        .where((request) => request['edition'] == identity)
        .toList();
    final title =
        '${item['profile']['customer_name'] ?? item['profile']['name']}';
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ExpansionTile(
        key: PageStorageKey(identity),
        leading: const Icon(Icons.storefront_outlined),
        title: Text(title, style: Theme.of(context).textTheme.titleMedium),
        subtitle: Text(
          archived
              ? 'مؤرشف'
              : '${item['profile']['name']}${requests.isEmpty ? '' : ' • طلبات التفعيل (${requests.length})'}',
        ),
        onExpansionChanged: (open) {
          if (open) {
            openCustomers.add(identity);
            if (customerExports) unawaited(refreshExports());
          } else {
            openCustomers.remove(identity);
          }
        },
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('المالك ${item['owner_name']} · ${item['owner_phone']}'),
          for (final key in [
            'phone',
            'address',
            'email',
            'subscription',
            'notes',
          ])
            if ('${item['profile'][key] ?? ''}'.isNotEmpty)
              Text('${item['profile'][key]}'),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!archived)
                OutlinedButton(
                  onPressed: busy ? null : () => customerForm(context, item),
                  child: const Text('تعديل'),
                ),
              TextButton(
                onPressed: busy ? null : () => archive(item),
                child: Text(archived ? 'استعادة' : 'أرشفة'),
              ),
            ],
          ),
          const Divider(height: 24),
          exportPanel(context, item, identity, archived),
          if (!archived) ...[
            const Divider(height: 24),
            activationPanel(context, identity, requests),
          ],
        ],
      ),
    );
  }

  Widget exportPanel(
    BuildContext context,
    Map<String, dynamic> item,
    String identity,
    bool archived,
  ) {
    final details = exportDetails[identity];
    final job = details?['job'] as Map? ?? {};
    final targets = job['targets'] as List? ?? const [];
    final working = job['status'] == 'running';
    final step = job['step'] as int? ?? 0;
    const stages = [
      'تهيئة ملفات الزبون',
      'ترجمة الباك إند',
      'تجميع ملفات ويندوز',
      'التحقق من ملفات النسخة',
      'ضغط ملف التنصيب',
    ];
    final files = details?['exports'] as List? ?? [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'ملفات التنصيب',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (!archived)
              FilledButton.tonalIcon(
                onPressed:
                    busy || working || versions.isEmpty || !customerExports
                    ? null
                    : () => export(context, item),
                icon: const Icon(Icons.archive_outlined),
                label: const Text('تصدير نسخة'),
              ),
          ],
        ),
        if (working && targets.isEmpty) ...[
          const SizedBox(height: 8),
          Text(
            '${job['version']} • ${step == 1 && versions.isNotEmpty && job['version'] != versions.first ? 'بناء الإصدار السابق' : stages[step]}',
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: step / stages.length),
          const SizedBox(height: 4),
          Text('اكتملت $step من ${stages.length} مراحل'),
        ],
        for (final target in targets)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              _platformNames[target['platform']] ?? '${target['platform']}',
            ),
            subtitle: switch (target['status']) {
              'queued' => const Text('بالانتظار'),
              'complete' => const Text('الملف جاهز'),
              'failed' => Text('${target['message'] ?? 'تعذر التصدير.'}'),
              _ => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    target['platform'] == 'windows'
                        ? stages[(target['step'] as int).clamp(
                            0,
                            stages.length - 1,
                          )]
                        : const [
                            'تهيئة ملفات الواجهة',
                            'تحميل الاعتمادات',
                            'بناء نسخة المنصة',
                            'التحقق من ملفات النسخة',
                            'تجهيز ملف التنزيل',
                          ][(target['step'] as int).clamp(0, 4)],
                  ),
                  const SizedBox(height: 4),
                  LinearProgressIndicator(value: (target['step'] as int) / 5),
                ],
              ),
            },
          ),
        if (job['status'] == 'failed' && job['message'] != null)
          Text(
            '${job['message']}',
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (customerExports && details != null && !working && files.isEmpty)
          const Text('ماكو ملف تنصيب محفوظ لهذا الزبون.'),
        for (final file in files)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.description_outlined),
            title: Text('${file['filename']}'),
            subtitle: Text(
              [
                _platformNames[file['platform']] ?? 'Windows',
                if (file['version'] != null) 'v${file['version']}',
                MaterialLocalizations.of(context).formatCompactDate(
                  DateTime.fromMillisecondsSinceEpoch(
                    (file['created_at'] as int) * 1000,
                  ),
                ),
                if (file['file'] != null) '${file['file']}',
              ].join(' · '),
            ),
            trailing: file['download_id'] is String
                ? IconButton(
                    tooltip: 'تنزيل ملف التنصيب',
                    icon: const Icon(Icons.download),
                    onPressed: busy
                        ? null
                        : () => run(
                            () => downloadInstaller(
                              file['download_id'] as String,
                              file['filename'] as String,
                              passwordLogin ? '' : password.text.trim(),
                            ),
                          ),
                  )
                : null,
          ),
      ],
    );
  }

  Widget activationPanel(
    BuildContext context,
    String identity,
    List<Map<String, dynamic>> requests,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('التفعيل', style: Theme.of(context).textTheme.titleMedium),
            OutlinedButton(
              onPressed: busy
                  ? null
                  : () => offlineActivation(context, identity),
              child: const Text('تفعيل يدوي'),
            ),
          ],
        ),
        if (requests.isEmpty) const Text('ماكو طلب تفعيل بانتظار الموافقة.'),
        for (final request in requests)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              request['source'] == 'lan'
                  ? 'طلب من الشبكة المحلية'
                  : 'طلب أونلاين',
            ),
            subtitle: Text(
              request['source'] == 'lan'
                  ? 'معرّف الجهاز ${request['fingerprint']}'
                  : '${request['created_at']}',
            ),
            trailing: FilledButton(
              onPressed: busy ? null : () => issue(identity, item: request),
              child: const Text('موافقة'),
            ),
          ),
        if (activationNotices[identity] case final notice?) Text(notice),
        if (licenses[identity] case final license?) ...[
          SelectableText(license, textDirection: TextDirection.ltr),
          TextButton(
            onPressed: () => Clipboard.setData(ClipboardData(text: license)),
            child: const Text('نسخ الرمز'),
          ),
        ],
      ],
    );
  }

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
                  if (!customerExports)
                    const Text(
                      'أعد تشغيل سيرفر الأدمن لتظهر ملفات التنصيب وتحديثات التصدير.',
                    ),
                  customersPage(context),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class CloudPlatformAdmin extends StatefulWidget {
  const CloudPlatformAdmin({super.key});
  @override
  State<CloudPlatformAdmin> createState() => _CloudPlatformAdminState();
}

class _CloudPlatformAdminState extends State<CloudPlatformAdmin> {
  final client = http.Client();
  List<Map<String, dynamic>> accounts = [];
  List<Map<String, dynamic>> stores = [];
  List<Map<String, dynamic>> requests = [];
  Map<String, dynamic> activity = {};
  String csrf = '';
  String section = 'accounts';
  int? selectedAccountId;
  bool loading = true;
  String? error;
  BuildContext? _pageContext;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    client.close();
    super.dispose();
  }

  Future<Map<String, dynamic>> api(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    final request = http.Request(
      method,
      Uri.parse('${Uri.base.origin}/admin-api/platform$path'),
    );
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode({...body, 'csrf_token': csrf});
    }
    final response = await client.send(request).then(http.Response.fromStream);
    Map<String, dynamic> data;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('استجابة الخادم غير صالحة.');
      }
      data = decoded;
    } on FormatException {
      if (response.statusCode >= 400) {
        throw FormatException(
          'تعذر حفظ المتجر (HTTP ${response.statusCode}). حدّث الصفحة وحاول مرة ثانية.',
        );
      }
      rethrow;
    }
    if (response.statusCode >= 400) {
      if (response.statusCode == 401) {
        webRedirect('/login');
      }
      throw FormatException(
        data['message']?.toString() ?? 'تعذّر إكمال العملية.',
      );
    }
    return data;
  }

  void webRedirect(String path) {
    // Flask keeps the platform session in its HttpOnly cookie.
    // A navigation lets its normal login route handle an expired session.
    redirectAdminPlatform(path);
  }

  Future<void> load() async {
    if (mounted)
      setState(() {
        loading = true;
        error = null;
      });
    try {
      final data = await api('');
      if (!mounted) return;
      setState(() {
        csrf = data['csrf_token'] as String? ?? '';
        accounts = List<Map<String, dynamic>>.from(
          data['accounts'] as List? ?? [],
        );
        stores = List<Map<String, dynamic>>.from(data['stores'] as List? ?? []);
        requests = List<Map<String, dynamic>>.from(
          data['requests'] as List? ?? [],
        );
        activity = Map<String, dynamic>.from(data['activity'] as Map? ?? {});
        loading = false;
      });
    } catch (exception) {
      if (mounted)
        setState(() {
          error = exception.toString().replaceFirst('FormatException: ', '');
          loading = false;
        });
    }
  }

  List<Map<String, dynamic>> storesFor(int accountId) =>
      stores.where((store) => store['account_id'] == accountId).toList();

  String storeUrl(Map<String, dynamic> account, Map<String, dynamic> store) =>
      '${Uri.base.origin}/${account['username']}/${store['slug']}/pos';

  Future<void> copyStoreUrl(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('تم نسخ رابط المتجر')));
  }

  Future<void> createStore(Map<String, dynamic> account) async {
    final data = await showDialog<Map<String, dynamic>>(
      context: _pageContext ?? context,
      barrierDismissible: false,
      builder: (_) => CustomerForm(
        storeMode: true,
        onlineAvailable: false,
        activity: activity,
        onSave: (form) async {
          await api(
            '/accounts/${account['id']}/stores',
            method: 'POST',
            body: form,
          );
        },
      ),
    );
    if (data != null && mounted) await load();
  }

  Future<void> createAccount() async {
    final form = GlobalKey<FormState>();
    final fields = {
      for (final key in [
        'username',
        'display_name',
        'contact_name',
        'email',
        'phone',
        'address',
        'notes',
        'password',
      ])
        key: TextEditingController(),
    };
    String plan = 'unassigned';
    try {
      final result = await showDialog<bool>(
        context: _pageContext ?? context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: const Text('إنشاء حساب زبون'),
            scrollable: true,
            content: SizedBox(
              width: 560,
              child: Form(
                key: form,
                child: Column(
                  children: [
                    for (final entry in const {
                      'username': 'اسم المستخدم',
                      'display_name': 'اسم الحساب',
                      'contact_name': 'اسم الزبون الكامل',
                      'email': 'البريد الإلكتروني',
                      'phone': 'رقم الهاتف',
                      'address': 'العنوان',
                      'notes': 'ملاحظات',
                      'password': 'كلمة مرور أولية للمالك',
                    }.entries)
                      TextFormField(
                        controller: fields[entry.key],
                        obscureText: entry.key == 'password',
                        maxLines: entry.key == 'notes' ? 3 : 1,
                        keyboardType: entry.key == 'email'
                            ? TextInputType.emailAddress
                            : TextInputType.text,
                        decoration: InputDecoration(labelText: entry.value),
                        validator: (value) {
                          final text = value?.trim() ?? '';
                          if (const {
                                'username',
                                'display_name',
                                'contact_name',
                                'password',
                              }.contains(entry.key) &&
                              text.isEmpty)
                            return 'مطلوب';
                          if (entry.key == 'username' &&
                              (text.length < 3 ||
                                  !RegExp(
                                    r'^[a-z0-9](?:[a-z0-9_-]{1,78}[a-z0-9])?$',
                                  ).hasMatch(text)))
                            return 'استخدم اسم مستخدم إنجليزياً من 3 إلى 80 حرفاً.';
                          if (entry.key == 'password' && text.length < 12)
                            return 'كلمة المرور تحتاج 12 حرفاً على الأقل.';
                          if (entry.key == 'email' &&
                              text.isNotEmpty &&
                              !RegExp(
                                r'^[^\s@]+@[^\s@]+\.[^\s@]+$',
                              ).hasMatch(text))
                            return 'البريد الإلكتروني غير صالح.';
                          if (entry.key == 'phone' &&
                              text.isNotEmpty &&
                              !RegExp(r'^\+?[0-9]{6,20}$').hasMatch(
                                text.replaceAll(RegExp(r'[\s()-]'), ''),
                              ))
                            return 'رقم الهاتف غير صالح.';
                          if (entry.key == 'email' &&
                              text.isEmpty &&
                              (fields['phone']?.text.trim().isEmpty ?? true))
                            return 'أدخل البريد أو الهاتف على الأقل.';
                          if (entry.key == 'phone' &&
                              text.isEmpty &&
                              (fields['email']?.text.trim().isEmpty ?? true))
                            return 'أدخل البريد أو الهاتف على الأقل.';
                          return null;
                        },
                      ),
                    DropdownButtonFormField<String>(
                      initialValue: plan,
                      decoration: const InputDecoration(
                        labelText: 'الباقة المطلوبة',
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'unassigned',
                          child: Text('غير محددة'),
                        ),
                        DropdownMenuItem(
                          value: 'trial',
                          child: Text('تجريبية'),
                        ),
                        DropdownMenuItem(value: 'basic', child: Text('أساسية')),
                        DropdownMenuItem(value: 'pro', child: Text('احترافية')),
                      ],
                      onChanged: (value) =>
                          update(() => plan = value ?? 'unassigned'),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () {
                  if (form.currentState!.validate())
                    Navigator.pop(dialogContext, true);
                },
                child: const Text('إنشاء الحساب'),
              ),
            ],
          ),
        ),
      );
      if (result != true) return;
      await api(
        '/accounts',
        method: 'POST',
        body: {
          for (final entry in fields.entries)
            entry.key: entry.value.text.trim(),
          'requested_plan': plan,
        },
      );
      if (mounted) {
        setState(() {
          section = 'accounts';
          selectedAccountId = null;
        });
        await load();
      }
    } catch (exception) {
      if (mounted)
        ScaffoldMessenger.of(_pageContext ?? context).showSnackBar(
          SnackBar(
            content: Text(
              exception.toString().replaceFirst('FormatException: ', ''),
            ),
          ),
        );
    } finally {
      for (final value in fields.values) {
        value.dispose();
      }
    }
  }

  Future<void> reviewActivation(
    Map<String, dynamic> item,
    String decision,
  ) async {
    try {
      await api(
        '/activation/${item['id']}/$decision',
        method: 'POST',
        body: const {},
      );
      await load();
    } catch (exception) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              exception.toString().replaceFirst('FormatException: ', ''),
            ),
          ),
        );
    }
  }

  Future<void> requestStoreActivation(Map<String, dynamic> store) async {
    try {
      await api(
        '/stores/${store['id']}/activation-request',
        method: 'POST',
        body: const {},
      );
      await load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم إرسال المتجر إلى طلبات التفعيل')),
        );
      }
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              exception.toString().replaceFirst('FormatException: ', ''),
            ),
          ),
        );
      }
    }
  }

  Future<void> signOut() async {
    try {
      await api('/logout', method: 'POST', body: const {});
    } catch (_) {}
    webRedirect('/login');
  }

  Widget accountCard(Map<String, dynamic> account) {
    final id = account['id'] as int;
    final count = storesFor(id).length;
    return Card.outlined(
      child: ListTile(
        leading: const CircleAvatar(child: Icon(Icons.storefront)),
        title: Text(account['display_name'] as String? ?? ''),
        subtitle: Text(
          '@${account['username']} · ${account['contact_name']} · $count متجر',
        ),
        trailing: const Icon(Icons.chevron_left),
        onTap: () => setState(() => selectedAccountId = id),
      ),
    );
  }

  Widget accountDetails(Map<String, dynamic> account) {
    final id = account['id'] as int;
    final items = storesFor(id);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextButton.icon(
          onPressed: () => setState(() => selectedAccountId = null),
          icon: const Icon(Icons.arrow_forward),
          label: const Text('كل الحسابات'),
          style: TextButton.styleFrom(alignment: Alignment.centerRight),
        ),
        Card.outlined(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  account['display_name'] as String? ?? '',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                Text('@${account['username']} · ${account['contact_name']}'),
                Text(
                  '${account['email'] ?? 'بدون بريد'} · ${account['phone'] ?? 'بدون هاتف'}',
                ),
                if ((account['address'] ?? '').toString().isNotEmpty)
                  Text(account['address'] as String),
              ],
            ),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                'متاجر الحساب',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            FilledButton.icon(
              onPressed: () => createStore(account),
              icon: const Icon(Icons.add_business),
              label: const Text('إنشاء متجر'),
            ),
          ],
        ),
        if (items.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(18),
              child: Text('ماكو متاجر لهذا الحساب بعد.'),
            ),
          ),
        for (final store in items)
          Card.outlined(
            child: ExpansionTile(
              title: Text(store['display_name'] as String? ?? ''),
              subtitle: Text(
                '/${account['username']}/${store['slug']} · ${store['status']}',
              ),
              childrenPadding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
              children: [
                Builder(
                  builder: (context) {
                    final storeRequests = requests
                        .where((request) => request['store_id'] == store['id'])
                        .toList();
                    if (storeRequests.isNotEmpty) {
                      return Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          'طلب التفعيل: ${storeRequests.first['status']}',
                        ),
                      );
                    }
                    if (store['status'] == 'active') return const SizedBox();
                    return Align(
                      alignment: Alignment.centerRight,
                      child: OutlinedButton.icon(
                        onPressed: () => requestStoreActivation(store),
                        icon: const Icon(Icons.outgoing_mail),
                        label: const Text('إرسال إلى طلبات التفعيل'),
                      ),
                    );
                  },
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    'رابط المتجر',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                SelectableText(
                  storeUrl(account, store),
                  textDirection: TextDirection.ltr,
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => copyStoreUrl(storeUrl(account, store)),
                      icon: const Icon(Icons.copy),
                      label: const Text('نسخ الرابط'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: () => openStoreLink(storeUrl(account, store)),
                      icon: const Icon(Icons.open_in_new),
                      label: const Text('فتح بتبويب جديد'),
                    ),
                  ],
                ),
                if (store['status'] != 'active')
                  const Text(
                    'المتجر ينتظر التفعيل، وقد لا يفتح للزبائن قبل الموافقة.',
                  ),
                Text(
                  'نوع النشاط: ${store['settings']?['preset'] ?? 'غير محدد'}',
                ),
                Text(
                  'المطبخ: ${store['settings']?['kitchen_enabled'] == true ? 'مفعّل' : 'متوقف'}',
                ),
                Text(
                  'التبويبات: ${(store['settings']?['tabs'] as Map? ?? {}).entries.where((entry) => entry.value == true).map((entry) => entry.key).join('، ')}',
                ),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff176e65)),
      useMaterial3: true,
    ),
    builder: (context, child) => Directionality(
      textDirection: TextDirection.rtl,
      child: child ?? const SizedBox.shrink(),
    ),
    home: Builder(
      builder: (pageContext) {
        _pageContext = pageContext;
        return Scaffold(
          appBar: AppBar(
            title: const Text('إدارة Moon POS'),
            actions: [
              IconButton(
                tooltip: 'تحديث',
                onPressed: load,
                icon: const Icon(Icons.refresh),
              ),
              IconButton(
                tooltip: 'تسجيل الخروج',
                onPressed: signOut,
                icon: const Icon(Icons.logout),
              ),
            ],
          ),
          body: loading
              ? const Center(child: CircularProgressIndicator())
              : error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(error!),
                      FilledButton(
                        onPressed: load,
                        child: const Text('إعادة المحاولة'),
                      ),
                    ],
                  ),
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1120),
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (selectedAccountId != null &&
                              accounts
                                  .where(
                                    (item) => item['id'] == selectedAccountId,
                                  )
                                  .isNotEmpty)
                            Expanded(
                              child: SingleChildScrollView(
                                child: accountDetails(
                                  accounts.firstWhere(
                                    (item) => item['id'] == selectedAccountId,
                                  ),
                                ),
                              ),
                            )
                          else ...[
                            Wrap(
                              spacing: 8,
                              children: [
                                ChoiceChip(
                                  label: Text('الحسابات (${accounts.length})'),
                                  selected: section == 'accounts',
                                  onSelected: (_) => setState(() {
                                    section = 'accounts';
                                    selectedAccountId = null;
                                  }),
                                ),
                                ChoiceChip(
                                  label: Text(
                                    'طلبات التفعيل (${requests.length})',
                                  ),
                                  selected: section == 'requests',
                                  onSelected: (_) => setState(() {
                                    section = 'requests';
                                    selectedAccountId = null;
                                  }),
                                ),
                              ],
                            ),
                            if (section == 'accounts') ...[
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      'الحسابات',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.headlineSmall,
                                    ),
                                  ),
                                  FilledButton.icon(
                                    onPressed: createAccount,
                                    icon: const Icon(Icons.person_add_alt),
                                    label: const Text('إنشاء حساب'),
                                  ),
                                ],
                              ),
                              Expanded(
                                child: accounts.isEmpty
                                    ? const Center(
                                        child: Text('ماكو حسابات بعد.'),
                                      )
                                    : ListView(
                                        children: accounts
                                            .map(accountCard)
                                            .toList(),
                                      ),
                              ),
                            ] else
                              Expanded(
                                child: requests.isEmpty
                                    ? const Center(
                                        child: Text('ماكو طلبات تفعيل معلقة.'),
                                      )
                                    : ListView(
                                        children: requests
                                            .map(
                                              (item) => Card.outlined(
                                                child: ListTile(
                                                  title: Text(
                                                    item['store_name']
                                                            as String? ??
                                                        '',
                                                  ),
                                                  subtitle: Text(
                                                    '@${item['username']}/${item['slug']} · ${item['status']}',
                                                  ),
                                                  isThreeLine: true,
                                                  trailing: Wrap(
                                                    spacing: 4,
                                                    children: [
                                                      TextButton(
                                                        onPressed: () =>
                                                            reviewActivation(
                                                              item,
                                                              'reject',
                                                            ),
                                                        child: const Text(
                                                          'رفض',
                                                        ),
                                                      ),
                                                      FilledButton(
                                                        onPressed: () =>
                                                            reviewActivation(
                                                              item,
                                                              'approve',
                                                            ),
                                                        child: const Text(
                                                          'تفعيل',
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            )
                                            .toList(),
                                      ),
                              ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
        );
      },
    ),
  );
}

class CustomerForm extends StatefulWidget {
  const CustomerForm({
    super.key,
    this.item,
    this.storeMode = false,
    required this.onlineAvailable,
    this.activity = const {},
    this.onKeyBackup,
    this.onSave,
  });
  final Map<String, dynamic>? item;
  final bool storeMode;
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
  late Map<String, dynamic> branding;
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
      'branding': branding,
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
    branding = {
      ...defaultBranding,
      ...Map<String, dynamic>.from(settings['branding'] as Map? ?? {}),
    };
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
          Text(
            widget.storeMode
                ? (widget.item == null ? 'متجر جديد' : 'تعديل بيانات المتجر')
                : (widget.item == null ? 'زبون جديد' : 'تعديل بيانات الزبون'),
          ),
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
                  section(
                    widget.storeMode ? 'معلومات المتجر' : 'معلومات الزبون',
                    fieldWidth,
                    [
                      if (widget.storeMode)
                        field(
                          'store_slug',
                          'اسم المستخدم في الرابط',
                          required: true,
                          validate: (value) =>
                              RegExp(
                                r'^[a-z0-9](?:[a-z0-9-]{0,78}[a-z0-9])?$',
                              ).hasMatch(value.trim())
                              ? null
                              : 'استخدم أحرفاً إنجليزية صغيرة وأرقاماً وشرطة فقط.',
                        ),
                      field('customer_name', 'اسم الزبون', required: true),
                      field('phone', 'الهاتف'),
                      field('address', 'العنوان'),
                      field('notes', 'الملاحظات'),
                      field('email', 'البريد الإلكتروني'),
                      field('subscription', 'الاشتراك'),
                    ],
                  ),
                  if (creating && !widget.storeMode)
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
                  section('الهوية البصرية', innerWidth, [
                    BrandingEditor(
                      value: branding,
                      onChanged: (v) => setState(() => branding = v),
                      showLogoColorChoice: widget.storeMode,
                    ),
                  ]),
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
          child: Text(
            saving ? 'جارٍ الحفظ…' : (widget.storeMode ? 'حفظ المتجر' : 'حفظ'),
          ),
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
