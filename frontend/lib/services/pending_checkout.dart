import 'dart:convert';
import 'dart:math';

import 'checkout_store_native.dart'
    if (dart.library.html) 'checkout_store_web.dart'
    as storage;

class PendingCheckout {
  const PendingCheckout(this.key, this.scope, this.body, {this.review});

  final String key;
  final String scope;
  final Map<String, dynamic> body;
  final String? review;

  static PendingCheckout create(String scope, Map<String, dynamic> body) {
    final random = Random.secure();
    final suffix = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final key = 'sale-${DateTime.now().microsecondsSinceEpoch}-$suffix';
    return PendingCheckout(key, scope, {...body, 'checkout_key': key});
  }

  static PendingCheckout? firstFor(String scope) {
    final keys = storage.checkoutKeys().toList()..sort();
    for (final key in keys) {
      final raw = storage.readCheckout(key);
      if (raw == null) continue;
      final record = jsonDecode(raw) as Map<String, dynamic>;
      if (record['scope'] == scope) {
        return PendingCheckout(
          key,
          scope,
          record['body'],
          review: record['review'],
        );
      }
    }
    return null;
  }

  static int countFor(String scope) {
    var count = 0;
    for (final key in storage.checkoutKeys()) {
      final raw = storage.readCheckout(key);
      if (raw == null) continue;
      try {
        final record = jsonDecode(raw) as Map<String, dynamic>;
        if (record['scope'] == scope) count++;
      } catch (_) {}
    }
    return count;
  }

  static String? cachedTarget(String scope) {
    final raw = storage.readCheckout('target');
    if (raw == null) return null;
    final target = jsonDecode(raw) as Map<String, dynamic>;
    return target['scope'] == scope ? target['target'] as String : null;
  }

  static void cacheTarget(String scope, String target) => storage.writeCheckout(
    'target',
    jsonEncode({'scope': scope, 'target': target}),
  );

  void save() => storage.writeCheckout(
    key,
    jsonEncode({
      'scope': scope,
      'body': body,
      if (review != null) 'review': review,
    }),
  );

  PendingCheckout forReview(String message) =>
      PendingCheckout(key, scope, body, review: message);

  void remove() => storage.deleteCheckout(key);
}
