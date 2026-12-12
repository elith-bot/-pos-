import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

String get adminUrl => Uri.base.origin;
String get adminSession => '';

Future<void> downloadInstaller(String id, String filename, String token) async {
  final path = '/admin-api/exports/${Uri.encodeComponent(id)}';
  final headers = web.Headers()..set('X-POS-Installer', 'binary');
  if (token.isNotEmpty) headers.set('Authorization', 'Bearer $token');
  final response = await web.window
      .fetch(path.toJS, web.RequestInit(headers: headers))
      .toDart;
  if (response.status == 401) {
    throw const FormatException('سجّل الدخول مجدداً لتنزيل الملف.');
  }
  if (response.status == 404) {
    throw const FormatException('ملف التنصيب غير موجود. أعد تصدير النسخة.');
  }
  final size = int.tryParse(response.headers.get('Content-Length') ?? '');
  if (response.status != 200 || (size != null && size <= 2)) {
    throw const FormatException(
      'تعذّر تنزيل ملف تنصيب مكتمل. أعد تصدير النسخة.',
    );
  }

  final file = await response.blob().toDart;
  if (file.size <= 2 || (size != null && file.size != size)) {
    throw const FormatException('تنزيل الملف غير مكتمل. حاول تنزيله مجدداً.');
  }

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
