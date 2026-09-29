import 'dart:io';

import 'package:cashier_pos/db.dart';
import 'package:cashier_pos/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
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
    final tmp = Directory.systemTemp.createTempSync('resto_admin_test');
    final db = (await tester.runAsync(
      () => AppDb.openAt(p.join(tmp.path, 'resto_pos.db')),
    ))!;
    AppDb.instanceForTesting = db;
    addTearDown(() async {
      AppDb.instanceForTesting = null;
      await tester.runAsync(db.close);
      tmp.deleteSync(recursive: true);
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
    // SQLite I/O runs on real time, not the test's fake clock.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('إعدادات المطعم').last);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('حفظ جميع البيانات'), findsOneWidget);
    expect(db.getString('restaurant_name'), 'Test Restaurant');
    await tester.pumpWidget(const SizedBox());
  });
}
