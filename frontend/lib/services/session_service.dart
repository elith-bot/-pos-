import 'dart:convert';
import 'local_store_native.dart' if (dart.library.html) 'local_store_web.dart';
import '../models/user_model.dart';

class SessionService {
  static String get _tenantScope => Uri.tryParse(hostedStoreServer ?? '')?.path ?? '';
  static String get _sessionKey => 'app_cashier_user_session$_tenantScope';
  static String get _tokenKey => 'app_cashier_token$_tenantScope';

  static String? get token => store[_tokenKey];
  static String get serverUrl {
    if (hostedStoreServer case final url?) return url;
    if (const bool.fromEnvironment('POS_PACKAGED')) return localServer;
    if (const bool.fromEnvironment('POS_CLIENT_EXPORT')) {
      final configured = const String.fromEnvironment('POS_SERVER_URL');
      return configured.isEmpty ? localServer : configured;
    }
    if (const bool.fromEnvironment('POS_DEMO')) return 'http://127.0.0.1:5051';
    return store['app_cashier_server'] ?? 'http://127.0.0.1:5000';
  }
  static void saveServerUrl(String url) =>
      store['app_cashier_server'] = url;

  static Future<void> saveSession(UserModel user, {String? token}) async {
    try {
      final jsonStr = json.encode({
        'id': user.id,
        'username': user.username,
        'full_name': user.fullName,
        'role': user.role,
        'is_active': user.isActive,
        'created_at': user.createdAt,
      });
      store[_sessionKey] = jsonStr;
      if (token != null) store[_tokenKey] = token;
    } catch (e) {
      print('Save session error: $e');
    }
  }

  static Future<UserModel?> loadSession() async {
    try {
      final jsonStr = store[_sessionKey];
      if (jsonStr != null && jsonStr.isNotEmpty) {
        final data = json.decode(jsonStr);
        return UserModel.fromJson(data);
      }
    } catch (e) {
      print('Load session error: $e');
    }
    return null;
  }

  static Future<void> clearSession() async {
    try {
      store.remove(_sessionKey);
      store.remove(_tokenKey);
    } catch (e) {
      print('Clear session error: $e');
    }
  }
}
