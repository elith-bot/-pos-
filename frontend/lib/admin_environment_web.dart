import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

String get adminUrl => Uri.base.origin;
String get adminSession => '';

Future<void> downloadInstaller(String id, String filename, String token) async {
  final headers = web.Headers()..set('Authorization', 'Bearer $token');
  final response = await web.window
      .fetch('/admin-api/exports/$id'.toJS, web.RequestInit(headers: headers))
      .toDart;
  if (!response.ok) throw const FormatException('تعذّر تنزيل ملف التنصيب.');
  final blob = await response.blob().toDart;
  final url = web.URL.createObjectURL(blob);
  final link = web.HTMLAnchorElement()..href = url..download = filename;
  web.document.body?.appendChild(link);
  link.click();
  link.remove();
  Timer(const Duration(seconds: 30), () => web.URL.revokeObjectURL(url));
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
