import 'dart:async';
import 'dart:convert';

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
  final session = TextEditingController(text: adminSession);
  final requestCode = TextEditingController();
  List<Map<String, dynamic>> customers = [];
  List<Map<String, dynamic>> pending = [];
  List<String> versions = [];
  bool relayReady = false;
  bool authenticated = false;
  bool busy = false;
  bool showArchived = false;
  bool reuse = true;
  String? error;
  String? license;
  String? result;
  int section = 0;

  @override
  void initState() {
    super.initState();
    if (adminSession.isNotEmpty) unawaited(run(load));
  }

  @override
  void dispose() {
    client.close();
    session.dispose();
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
    req.headers['Authorization'] = 'Bearer ${session.text.trim()}';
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
      throw FormatException('${data['message'] ?? 'تعذر إكمال العملية.'}');
    }
    return data;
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
      relayReady = data['online'] == true;
    });
  }

  Future<void> loadPending() async {
    final data = await api('pending');
    if (mounted)
      setState(() {
        pending = List<Map<String, dynamic>>.from(data['requests'] as List);
      });
  }

  Future<void> customerForm(
    BuildContext context, [
    Map<String, dynamic>? item,
  ]) async {
    final data = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => CustomerForm(item: item, onlineAvailable: relayReady),
    );
    if (data == null || !mounted) return;
    await run(() async {
      if (item == null) {
        await api('customers', method: 'POST', body: data);
      } else {
        await api('customers/${item['id']}', method: 'PUT', body: data);
      }
      await load();
    });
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
      final data = await api(
        'customers/${item['id']}/export',
        method: 'POST',
        body: {'version': version},
      );
      if (mounted)
        setState(() => result = 'ملف التنصيب على جهاز الأدمن\n${data['file']}');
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
        'online': item != null,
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
      if (relayReady) ...[
        OutlinedButton.icon(
          onPressed: busy ? null : () => run(loadPending),
          icon: const Icon(Icons.refresh),
          label: const Text('تحديث طلبات التفعيل أونلاين'),
        ),
        for (final item in pending)
          Card(
            child: ListTile(
              title: Text('${item['customer']}'),
              subtitle: Text('${item['created_at']}'),
              trailing: FilledButton(
                onPressed: busy ? null : () => issue(item: item),
                child: const Text('موافقة'),
              ),
            ),
          ),
      ] else
        const Text(
          'تحتاج طلبات الأونلاين إلى إعداد خدمة التفعيل على جهاز الإدارة.',
        ),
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
        appBar: AppBar(title: const Text('إدارة الكاشير')),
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
                if (!authenticated) ...[
                  TextField(
                    controller: session,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'رمز دخول لوحة الأدمن',
                    ),
                    onSubmitted: (_) => run(load),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: busy ? null : () => run(load),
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
                    onSelectionChanged: (value) =>
                        setState(() => section = value.first),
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
  const CustomerForm({super.key, this.item, required this.onlineAvailable});
  final Map<String, dynamic>? item;
  final bool onlineAvailable;
  @override
  State<CustomerForm> createState() => _CustomerFormState();
}

class _CustomerFormState extends State<CustomerForm> {
  final form = GlobalKey<FormState>();
  final values = <String, String>{};
  bool online = false;
  String preset = 'general';

  Widget field(
    String key,
    String label, {
    bool required = false,
    bool secret = false,
  }) => TextFormField(
    initialValue: widget.item?['profile'][key]?.toString(),
    obscureText: secret,
    decoration: InputDecoration(labelText: label),
    validator: (value) =>
        required && (value == null || value.trim().isEmpty) ? 'مطلوب' : null,
    onSaved: (value) => values[key] = value ?? '',
  );

  Widget section(String title, double fieldWidth, List<Widget> fields) =>
      Padding(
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
    return AlertDialog(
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
      title: Text(widget.item == null ? 'زبون جديد' : 'تعديل بيانات الزبون'),
      content: SizedBox(
        width: width,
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
                  section('معلومات المالك والأدمن — الحساب الأول', fieldWidth, [
                    field('owner_name', 'اسم المالك', required: true),
                    field(
                      'owner_phone',
                      'هاتف المالك لتسجيل الدخول',
                      required: true,
                    ),
                    field(
                      'password',
                      'كلمة مرور المالك',
                      required: true,
                      secret: true,
                    ),
                  ]),
                section('معلومات الكاشير وإعداداته الافتراضية', fieldWidth, [
                  field('name', 'اسم النشاط', required: true),
                  if (creating) ...[
                    field('vendor_name', 'اسم المجهّز'),
                    DropdownButtonFormField<String>(
                          isExpanded: true,
                      initialValue: preset,
                      decoration: const InputDecoration(
                        labelText: 'نوع النشاط',
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'general',
                          child: Text('نشاط عام'),
                        ),
                        DropdownMenuItem(
                          value: 'restaurant',
                          child: Text('مطعم أو مقهى'),
                        ),
                        DropdownMenuItem(
                          value: 'supermarket',
                          child: Text('سوبر ماركت'),
                        ),
                        DropdownMenuItem(
                          value: 'retail',
                          child: Text('متجر تجزئة'),
                        ),
                      ],
                      onChanged: (value) => setState(() => preset = value!),
                    ),
                  ],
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
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: () {
            if (!form.currentState!.validate()) return;
            form.currentState!.save();
            Navigator.pop(context, {
              ...values,
              'preset': preset,
              'online': online,
            });
          },
          child: const Text('حفظ'),
        ),
      ],
    );
  }
}
