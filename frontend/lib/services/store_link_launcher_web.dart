import 'dart:html' as html;

Future<void> openStoreLink(String url) async {
  html.window.open(url, '_blank', 'noopener,noreferrer');
}
