import 'package:flutter/foundation.dart';
import 'api_service.dart';

class SystemSettingsService {
  static final revision = ValueNotifier<int>(0);
  static Map<String, dynamic> values = {};
  static bool visible(String tab) {
    final enabled = (values['tabs'] as Map?)?[tab];
    return tab == 'inventory' ? enabled == true : enabled != false;
  }

  static bool get kitchenEnabled =>
      visible('inventory') && values['kitchen_enabled'] == true;
  static String get businessName =>
      values['business_name'] as String? ?? 'نظام الكاشير والمبيعات';
  static void apply(Map<String, dynamic> data) {
    values = Map<String, dynamic>.from(data['settings']);
    revision.value++;
  }

  static Future<void> refresh() async {
    final data = await ApiService.businessRequest('/api/settings');
    apply(data);
  }
}
