import 'store_link_launcher_stub.dart'
    if (dart.library.html) 'store_link_launcher_web.dart'
    as platform;

Future<void> openStoreLink(String url) => platform.openStoreLink(url);
