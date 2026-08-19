import 'package:cashier_pos/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  testWidgets('admin settings page builds without exceptions', (tester) async {
    await initializeDateFormatting('en');
    SharedPreferences.setMockInitialValues({
      'restaurant_name': 'Test Restaurant',
      'restaurant_address': 'Address',
      'restaurant_phones': '01000000000',
      'commercial_register': '123',
      'tax_number': '456',
    });
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: AdminDashboard(
            cashierName: '',
            openingBalance: 0,
            shiftStartedAt: null,
            products: const [],
            categories: const ['الكل'],
            addOns: const [],
            categoryImages: const {},
            onCatalogChanged: (_, _) async {},
            onAddOnsChanged: (_) async {},
            onCategoryImagesChanged: (_) async {},
            onSystemDataChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('إعدادات المطعم').last);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('حفظ جميع البيانات'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
