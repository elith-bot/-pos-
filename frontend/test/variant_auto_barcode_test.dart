import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starter_app/widgets/product_variants_editor.dart';

void main() {
  testWidgets('New measurements inherit barcode generation, with an opt-out', (tester) async {
    final barcode = TextEditingController(text: '20138625001');
    final price = TextEditingController();
    final drafts = <VariantDraft>[];
    var nextBarcode = 100;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(
      child: ProductVariantsEditor(
        hasVariants: true,
        sharedStock: true,
        sharedPrices: true,
        drafts: drafts,
        baseBarcodeCtrl: barcode,
        onGenerateBarcode: (_) async => '26120419270001001${nextBarcode++}',
        basePurchaseCtrl: price,
        baseSellingCtrl: price,
        onHasVariantsChanged: (_) {},
        onSharedStockChanged: (_) {},
        onSharedPricesChanged: (_) {},
        onSaveVariantType: (_, _) async => true,
      ),
    ))));

    Future<void> add(String value) async {
      final button = find.text('إضافة قياس');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)),
        value,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'إضافة'));
      await tester.pumpAndSettle();
    }

    await add('M');
    final first = drafts.single.barcodeCtrl.text;
    expect(first, matches(RegExp(r'^\d{20}$')));
    expect(first, isNot(barcode.text));
    final clear = find.byTooltip('مسح باركود القياس');
    await tester.ensureVisible(clear);
    await tester.tap(clear);
    expect(drafts.single.toJson(true, true)['barcode'], isEmpty);

    await add('XL');
    expect(drafts.first.barcodeCtrl.text, isEmpty);
    expect(drafts.last.barcodeCtrl.text, matches(RegExp(r'^\d{20}$')));
    barcode.clear();
    await add('XXL');
    expect(drafts.last.barcodeCtrl.text, isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    for (final draft in drafts) {
      draft.dispose();
    }
    barcode.dispose();
    price.dispose();
  });
}
