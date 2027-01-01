import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starter_app/widgets/brand_color_picker.dart';

void main() {
  testWidgets('HEX and transparency are returned together', (tester) async {
    ({String hex, int opacity})? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) => TextButton(
        onPressed: () async {
          result = await showDialog<({String hex, int opacity})>(
            context: context,
            builder: (_) => const BrandColorPicker(
              title: 'اللون الأساسي', initialColor: Colors.blue, initialOpacity: 80,
            ),
          );
        },
        child: const Text('فتح'),
      )),
    ));
    await tester.tap(find.text('فتح'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '#12AB34');
    await tester.pumpAndSettle();
    await tester.tap(find.text('اختيار'));
    await tester.pumpAndSettle();
    expect(result, (hex: '#12AB34', opacity: 80));
  });
}
