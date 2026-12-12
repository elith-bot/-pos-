import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

String get adminUrl => Uri.base.origin;
String get adminSession => '';

Future<void> downloadInstaller(String id, String token) async {
  final path = '/admin-api/exports/${Uri.encodeComponent(id)}';
  final headers = web.Headers();
  if (token.isNotEmpty) headers.set('Authorization', 'Bearer $token');
  final response = await web.window
      .fetch(path.toJS, web.RequestInit(method: 'HEAD', headers: headers))
      .toDart;
  if (response.status == 401) {
    throw const FormatException('سجّل الدخول مجدداً لتنزيل الملف.');
  }
  if (response.status == 404) {
    throw const FormatException('ملف التنصيب غير موجود. أعد تصدير النسخة.');
  }
  final size = int.tryParse(response.headers.get('Content-Length') ?? '');
  if (!response.ok || size == null || size <= 2) {
    throw const FormatException(
      'تعذّر تنزيل ملف تنصيب مكتمل. أعد تصدير النسخة.',
    );
  }

  // Use the browser download manager to stream the attachment from the server.
  if (token.isEmpty) {
    web.HTMLAnchorElement()
      ..href = path
      ..click();
    return;
  }

  // A form keeps the authorization out of the URL and the browser history.
  final form = web.HTMLFormElement()
    ..method = 'POST'
    ..action = path
    ..setAttribute('hidden', '');
  form.appendChild(
    web.HTMLInputElement()
      ..type = 'hidden'
      ..name = 'download_token'
      ..value = token,
  );
  web.document.body!.appendChild(form);
  form.submit();
  form.remove();
}

Future<bool> saveKeyBackup(String pem) async {
  final link = web.HTMLAnchorElement()
    ..href =
        'data:application/octet-stream;base64,${base64Encode(ascii.encode(pem))}'
    ..download = 'pos-signing-backup.pem';
  web.document.body?.appendChild(link);
  link.click();
  link.remove();
  return true;
}
