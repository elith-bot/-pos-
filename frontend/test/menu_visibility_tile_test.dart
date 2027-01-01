import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:starter_app/widgets/menu_visibility_tile.dart';

void main() {
  testWidgets('visibility changes preserve the other menu settings', (tester) async {
    Map<String, dynamic>? saved;
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: MenuVisibilityTile(productId: 7)),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(saved, {
        'enabled': true,
        'games': false,
        'public_origin': 'https://example.test',
        'hidden_products': [3, 7],
      });
    }, () => MockClient((request) async {
      if (request.method == 'PUT') {
        saved = jsonDecode(request.body) as Map<String, dynamic>;
      }
      return http.Response(jsonEncode({
        'enabled': true, 'games': false, 'public_origin': 'https://example.test',
        'hidden_products': [3],
      }), 200, headers: {'content-type': 'application/json'});
    }));
  });
}
