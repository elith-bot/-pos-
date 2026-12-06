import 'dart:io';

String get adminUrl => Platform.environment['POS_ADMIN_URL'] ?? '';
String get adminSession => Platform.environment['POS_ADMIN_SESSION'] ?? '';
