import 'dart:html' as html;
final store = html.window.localStorage;
String get localServer => html.window.location.origin;
String? get hostedStoreServer {
  final parts = (html.window.location.pathname ?? '').split('/').where((part) => part.isNotEmpty).toList();
  if (parts.length >= 3 && parts[2] == 'pos') {
    return '${html.window.location.origin}/${parts[0]}/${parts[1]}';
  }
  return null;
}
