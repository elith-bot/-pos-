import 'dart:io';
import 'local_store_native.dart' as preferences;

Directory get _directory =>
    Directory('${preferences.store.file.parent.path}/pending-checkouts');

File _file(String key) => File('${_directory.path}/$key.json');

String? readCheckout(String key) {
  final file = _file(key);
  return file.existsSync() ? file.readAsStringSync() : null;
}

void writeCheckout(String key, String value) {
  _directory.createSync(recursive: true);
  final target = _file(key);
  final staging = _directory.createTempSync('write-');
  final file = File('${staging.path}/value');
  try {
    file.writeAsStringSync(value, flush: true);
    file.renameSync(target.path);
  } finally {
    if (file.existsSync()) file.deleteSync();
    staging.deleteSync();
  }
}

void deleteCheckout(String key) {
  final file = _file(key);
  if (file.existsSync()) file.deleteSync();
}

Iterable<String> checkoutKeys() sync* {
  if (!_directory.existsSync()) return;
  for (final entity in _directory.listSync()) {
    if (entity is! File) continue;
    final name = entity.uri.pathSegments.last;
    if (name.startsWith('sale-') && name.endsWith('.json')) {
      yield name.substring(0, name.length - 5);
    }
  }
}
