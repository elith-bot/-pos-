import 'dart:convert';

import 'package:web/web.dart' as web;

String get adminUrl => Uri.base.origin;
String get adminSession => '';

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
