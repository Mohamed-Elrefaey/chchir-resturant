import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cashier_pos/db.dart';
import 'package:cashier_pos/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

// Renders every page to PNG for visual review:
//   SCREENSHOT_DIR=/some/dir flutter test test/ui_screenshots_test.dart
final _outDir = Platform.environment['SCREENSHOT_DIR'];

const _products = [
  Product(1, 'برجر كلاسيك', 'لحم بقري مشوي مع جبنة', 'برجر', 95, Icons.lunch_dining),
  Product(2, 'بيتزا مارجريتا', 'صلصة طماطم وموتزاريلا', 'بيتزا', 140, Icons.local_pizza,
      sizes: [ProductSize(name: 'صغير', price: 110), ProductSize(name: 'كبير', price: 170)]),
  Product(3, 'كفتة مشوية', 'بالكيلو', 'وجبات', 420, Icons.restaurant, soldByWeight: true),
  Product(4, 'بيبسي', 'كانز', 'مشروبات', 20, Icons.local_drink),
  Product(5, 'بطاطس', 'مقرمشة', 'إضافات', 35, Icons.tapas),
  Product(6, 'تشيكن رانش', 'صدور دجاج مقرمشة', 'برجر', 110, Icons.lunch_dining),
];
const _categories = ['الكل', 'برجر', 'بيتزا', 'وجبات', 'مشروبات', 'إضافات'];
const _addOns = [AddOn(1, 'جبنة إضافية', 15), AddOn(2, 'صوص حار', 5)];

Future<void> _loadFonts() async {
  final loader = FontLoader('Cairo')
    ..addFont(Future.value(ByteData.sublistView(
        File('assets/fonts/Cairo-Regular.ttf').readAsBytesSync())))
    ..addFont(Future.value(ByteData.sublistView(
        File('assets/fonts/Cairo-Bold.ttf').readAsBytesSync())));
  await loader.load();
  final flutterRoot = Platform.environment['FLUTTER_ROOT'] ??
      p.dirname(p.dirname(Platform.resolvedExecutable));
  final icons = File(p.join(flutterRoot, 'bin', 'cache', 'artifacts',
      'material_fonts', 'MaterialIcons-Regular.otf'));
  if (icons.existsSync()) {
    await (FontLoader('MaterialIcons')
          ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync()))))
        .load();
  }
}

Future<void> _seed(AppDb db) async {
  final shiftStart = DateTime(2026, 9, 29, 9);
  await db.setString('restaurant_name', 'مطعم شكشك');
  await db.setString('restaurant_address', 'المعادي - شارع 9');
  await db.setString('restaurant_phones', '01000000000');
  await db.setString('active_cashier_shift', jsonEncode({
    'startedAt': shiftStart.toIso8601String(),
    'cashier': 'محمد',
    'openingBalance': 500,
  }));
  await db.setStringList('catalog_products',
      _products.map((p) => jsonEncode(p.toJson())).toList());
  await db.setStringList('catalog_categories', _categories);
  await db.setStringList('catalog_addons',
      _addOns.map((a) => jsonEncode(a.toJson())).toList());
  await db.setStringList('restaurant_expenses', [
    jsonEncode({'title': 'خضار', 'amount': 250, 'createdAt': shiftStart.toIso8601String()}),
  ]);
  await db.setStringList('cashier_shifts', [
    jsonEncode({
      'startedAt': DateTime(2026, 9, 28, 9).toIso8601String(),
      'closedAt': DateTime(2026, 9, 28, 23).toIso8601String(),
      'cashier': 'أحمد',
      'openingBalance': 300,
      'sales': 4250,
      'ordersCount': 31,
    }),
  ]);
  await db.replaceAllDeliveryAreas([
    {'name': 'المعادي', 'fee': 25},
    {'name': 'حلوان', 'fee': 35},
  ]);
  await db.saveCustomer({
    'phone': '01234567890',
    'name': 'أحمد علي',
    'addresses': [{'name': 'شارع 9 عمارة 4', 'area': 'المعادي'}],
  });
  var n = 5000;
  for (final type in ['توصيل', 'صالة', 'تيك أواي', 'توصيل']) {
    await db.saveOrder({
      'number': n,
      'createdAt': shiftStart.add(Duration(minutes: n - 4990)).toIso8601String(),
      'type': type,
      'total': 215.0,
      'deliveryFee': type == 'توصيل' ? 25.0 : 0.0,
      'deliveryArea': type == 'توصيل' ? 'المعادي' : '',
      'cashier': 'محمد',
      'shiftStartedAt': shiftStart.toIso8601String(),
      'note': '',
      'customerPhone': type == 'توصيل' ? '01234567890' : '',
      'customerName': type == 'توصيل' ? 'أحمد علي' : '',
      'customerAddress': type == 'توصيل' ? 'شارع 9 عمارة 4' : '',
      'customerArea': type == 'توصيل' ? 'المعادي' : '',
      'items': [
        {'name': 'برجر كلاسيك', 'price': 95.0, 'quantity': 2.0, 'addOns': [], 'note': '', 'size': ''},
      ],
    });
    n++;
  }
}

Future<void> _shot(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
  final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  });
  File(p.join(_outDir!, '$name.png')).writeAsBytesSync(bytes!);
}

void main() {
  testWidgets('render all pages', (tester) async {
    final errors = <String>[];
    final original = FlutterError.onError;
    FlutterError.onError = (d) => errors.add(d.exceptionAsString().split('\n').first);
    await initializeDateFormatting('en');
    await tester.runAsync(_loadFonts);
    SharedPreferences.setMockInitialValues({});
    final tmp = Directory.systemTemp.createTempSync('resto_shots');
    final db = (await tester.runAsync(() async {
      final db = await AppDb.openAt(p.join(tmp.path, 'resto_pos.db'));
      await _seed(db);
      return db;
    }))!;
    AppDb.instanceForTesting = db;
    addTearDown(() async {
      AppDb.instanceForTesting = null;
      await tester.runAsync(db.close);
      tmp.deleteSync(recursive: true);
    });
    Directory(_outDir!).createSync(recursive: true);
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    final key = GlobalKey();

    Widget wrap(Widget child) => RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(),
        home: Directionality(textDirection: TextDirection.rtl, child: child),
      ),
    );

    await tester.pumpWidget(wrap(const CashierScreen()));
    await _shot(tester, key, '00_cashier_empty');
    for (final name in ['برجر كلاسيك', 'بيبسي', 'تشيكن رانش']) {
      final f = find.text(name);
      if (f.evaluate().isNotEmpty) {
        await tester.tap(f.first);
        await tester.pump();
      }
    }
    await _shot(tester, key, '01_cashier_cart_takeaway');
    // Sold-by-weight and sized products open their own dialogs.
    for (final (name, file) in [('كفتة مشوية', '01b_weight_dialog'), ('بيتزا مارجريتا', '01c_size_dialog')]) {
      await tester.tap(find.text(name).first);
      await tester.pump();
      await _shot(tester, key, file);
      // Pick 'كيلو إلا ربع' (0.75 kg → shows as a decimal quantity) / 'كبير'.
      await tester.tap(find.textContaining(name == 'كفتة مشوية' ? 'كيلو إلا ربع' : 'كبير').first);
      await tester.pump();
    }
    await _shot(tester, key, '01d_cashier_cart_full');
    // Scroll the cart to its last lines (weight + sized items).
    await tester.drag(find.text('تشيكن رانش').last, const Offset(0, -400));
    await tester.pump();
    await _shot(tester, key, '01e_cashier_cart_scrolled');
    for (final (label, file) in [('صالة', '02_cashier_dinein'), ('توصيل', '03_cashier_delivery')]) {
      final f = find.text(label);
      if (f.evaluate().isNotEmpty) {
        await tester.tap(f.first);
        await tester.pump();
      }
      await _shot(tester, key, file);
      if (label == 'صالة') {
        final service = find.descendant(
            of: find.ancestor(of: find.text('رسوم الخدمة'), matching: find.byType(Row)).first,
            matching: find.byType(TextField));
        if (service.evaluate().isNotEmpty) {
          await tester.enterText(service.first, '12.5');
          await tester.pump();
          await _shot(tester, key, '02b_cashier_dinein_service');
        }
      }
    }
    final area = find.text('المعادي');
    if (area.evaluate().isNotEmpty) {
      await tester.tap(area.first);
      await tester.pump();
      await _shot(tester, key, '03b_cashier_delivery_area');
    }

    await tester.pumpWidget(wrap(AdminDashboard(
      cashierName: 'محمد',
      openingBalance: 500,
      shiftStartedAt: DateTime(2026, 9, 29, 9),
      products: _products,
      categories: _categories,
      addOns: _addOns,
      categoryImages: const {},
      onCatalogChanged: (_, _) async {},
      onAddOnsChanged: (_) async {},
      onCategoryImagesChanged: (_) async {},
      onSystemDataChanged: () async {},
    )));
    const sections = [
      'الرئيسية', 'الطلبات', 'الشيفتات', 'المنتجات', 'الأصناف', 'الإضافات',
      'العملاء', 'المناطق', 'المصروفات', 'التقارير', 'إعدادات المطعم',
    ];
    for (var i = 0; i < sections.length; i++) {
      await tester.tap(find.text(sections[i]).first);
      await tester.pump();
      await _shot(tester, key, 'admin_${i.toString().padLeft(2, '0')}');
    }
    await tester.pumpWidget(const SizedBox());
    FlutterError.onError = original;
    File(p.join(_outDir!, '_errors.txt')).writeAsStringSync(errors.join('\n'));
    expect(errors, isEmpty, reason: errors.join('\n'));
  }, skip: _outDir == null);
}
