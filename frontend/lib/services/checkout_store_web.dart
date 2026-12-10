import 'local_store_web.dart' as preferences;

const _prefix = 'pos-checkout:';

String? readCheckout(String key) => preferences.store['$_prefix$key'];
void writeCheckout(String key, String value) =>
    preferences.store['$_prefix$key'] = value;
void deleteCheckout(String key) => preferences.store.remove('$_prefix$key');
Iterable<String> checkoutKeys() => preferences.store.keys
    .where((key) => key.startsWith('${_prefix}sale-'))
    .map((key) => key.substring(_prefix.length));
