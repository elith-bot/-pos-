import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

String get adminUrl => Uri.base.origin;
String get adminSession => '';
void redirectAdminPlatform(String path) => web.window.location.href = '${Uri.base.origin}$path';

Future<void> downloadInstaller(String id, String filename, String token) async {
  final path = '/admin-api/exports/${Uri.encodeComponent(id)}';
  final headers = web.Headers();
  if (token.isNotEmpty) headers.set('Authorization', 'Bearer $token');
  const chunkSize = 1024 * 1024;
  final parts = <JSAny>[];
  var total = 0;
  var offset = 0;
  do {
    final response = await web.window
        .fetch('$path?part=$offset'.toJS, web.RequestInit(headers: headers))
        .toDart;
    if (response.status == 401) {
      throw const FormatException('سجّل الدخول مجدداً لتنزيل الملف.');
    }
    if (response.status == 404) {
      throw const FormatException('ملف التنصيب غير موجود. أعد تصدير النسخة.');
    }
    if (response.status != 200) {
      throw const FormatException('تعذّر تنزيل ملف التنصيب. حاول مجدداً.');
    }
    final part = jsonDecode((await response.text().toDart).toDart) as Map;
    final bytes = base64Decode(part['data'] as String);
    if (offset == 0) total = part['total'] as int;
    final expected = (total - offset).clamp(0, chunkSize);
    if (total <= 2 ||
        part['total'] != total ||
        part['offset'] != offset ||
        bytes.length != expected) {
      throw const FormatException('تنزيل الملف غير مكتمل. حاول تنزيله مجدداً.');
    }
    parts.add(bytes.toJS);
    offset += bytes.length;
  } while (offset < total);

  final file = web.Blob(
    parts.toJS,
    web.BlobPropertyBag(type: 'application/octet-stream'),
  );
  final url = web.URL.createObjectURL(file);
  final link = web.HTMLAnchorElement()
    ..href = url
    ..download = filename
    ..setAttribute('hidden', '');
  web.document.body!.appendChild(link);
  try {
    link.click();
  } finally {
    link.remove();
    // Give the browser time to open the blob before releasing it.
    Timer(const Duration(minutes: 1), () => web.URL.revokeObjectURL(url));
  }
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
