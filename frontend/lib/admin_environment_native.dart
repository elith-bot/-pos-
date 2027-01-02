import 'dart:io';

import 'package:file_selector/file_selector.dart';

String get adminUrl => Platform.environment['POS_ADMIN_URL'] ?? '';
String get adminSession => Platform.environment['POS_ADMIN_SESSION'] ?? '';
void redirectAdminPlatform(String path) {}

Future<void> downloadInstaller(String id, String filename, String token) async {
  throw UnsupportedError('افتح لوحة الأدمن بالمتصفح لتنزيل الملف.');
}

Future<bool> saveKeyBackup(String pem) async {
  final location = await getSaveLocation(
    suggestedName: 'pos-signing-backup.pem',
  );
  if (location == null) return false;
  final file = File(location.path);
  if (await file.exists()) {
    throw const FormatException('اختر اسماً جديداً للنسخة الاحتياطية.');
  }
  await file.writeAsString(pem, flush: true);
  return true;
}
