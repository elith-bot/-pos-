import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:starter_app/models/user_model.dart';
import 'package:starter_app/screens/cashier_network_settings.dart';
import 'package:starter_app/services/api_service.dart';

void main() {
  testWidgets('each cashier network control follows its own role permission', (
    tester,
  ) async {
    final oldUser = ApiService.currentUser;
    addTearDown(() => ApiService.currentUser = oldUser);
    final client = () => MockClient((request) async {
      expect(request.url.path, '/api/cashier-link');
      return http.Response(
        jsonEncode({
          'name': 'Floor cashier',
          'host': true,
          'listening': true,
          'upstream': 'Shop management',
        }),
        200,
      );
    });

    await http.runWithClient(() async {
      for (final rights in [
        {'network.host'},
        {'network.connect'},
        {'network.host', 'network.connect'},
      ]) {
        ApiService.currentUser = UserModel(
          id: 1,
          username: 'test-user',
          fullName: 'Test user',
          role: 'custom',
          isActive: true,
          createdAt: '',
          permissions: rights,
        );
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: CashierNetworkSettings())),
        );
        await tester.pumpAndSettle();
        expect(
          find.byType(SwitchListTile),
          rights.contains('network.host') ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('الاتصال بكاشير رئيسي'),
          rights.contains('network.connect') ? findsOneWidget : findsNothing,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    }, client);
  });
}
