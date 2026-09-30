import 'dart:convert';
import 'dart:io';

import 'package:cashier_pos/db.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Map<String, dynamic> _order(
  int number,
  String createdAt, {
  String shift = '2026-09-29T08:00:00.000',
  double total = 100,
}) => {
  'number': number,
  'createdAt': createdAt,
  'type': 'توصيل',
  'total': total,
  'deliveryFee': 20.0,
  'deliveryArea': 'المعادي',
  'cashier': 'محمد',
  'shiftStartedAt': shift,
  'note': 'بدون بصل',
  'customerPhone': '01234567890',
  'customerName': 'أحمد',
  'customerAddress': 'شارع 9',
  'customerArea': 'المعادي',
  'items': [
    {
      'name': 'برجر',
      'price': 40.0,
      'quantity': 2.0,
      'soldByWeight': false,
      'addOns': [
        {'id': 1, 'name': 'جبنة', 'price': 10.0},
      ],
      'note': 'سبايسي',
      'size': 'كبير',
    },
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late String dbPath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('resto_db_test');
    dbPath = p.join(tmp.path, 'resto_pos.db');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('migrates SharedPreferences settings and table data', () async {
    SharedPreferences.setMockInitialValues({
      'restaurant_name': 'مطعم شكشك',
      'next_order_number': 5010,
      'restaurant_phone_numbers': ['01000000000', '01111111111'],
      'service_percent': 12.5,
      'takeaway_enabled': true,
      'cashier_orders': [
        jsonEncode({..._order(5009, '2026-09-29T10:00:00.000'), 'legacyFlag': 'x'}),
        jsonEncode(_order(5008, '2026-09-29T09:00:00.000')),
      ],
      'restaurant_customers': [
        jsonEncode({
          'phone': '01234567890',
          'name': 'أحمد',
          'addresses': [
            {'name': 'شارع 9', 'area': 'المعادي'},
            {'name': 'شارع 10', 'area': 'حلوان'},
          ],
        }),
      ],
      'restaurant_areas': [
        jsonEncode({'name': 'المعادي', 'fee': 25.0}),
        jsonEncode({'name': 'حلوان', 'fee': 30.0}),
      ],
    });

    final db = await AppDb.openAt(dbPath);
    try {
      expect(db.getString('restaurant_name'), 'مطعم شكشك');
      expect(db.getInt('next_order_number'), 5010);
      expect(db.getStringList('restaurant_phone_numbers'),
          ['01000000000', '01111111111']);
      expect(db.getDouble('service_percent'), 12.5);
      expect(db.getBool('takeaway_enabled'), true);

      // JSON blobs moved into tables and removed from kv.
      expect(db.containsKey('cashier_orders'), isFalse);
      expect(db.containsKey('restaurant_customers'), isFalse);
      expect(db.containsKey('restaurant_areas'), isFalse);

      final orders = await db.getOrders();
      expect(orders.map((o) => o['number']), [5009, 5008]);
      final first = orders.first;
      expect(first['legacyFlag'], 'x', reason: 'unknown fields survive');
      expect(first['customerName'], 'أحمد');
      expect(first['deliveryFee'], 20.0);
      final item = (first['items'] as List).single as Map;
      expect(item['name'], 'برجر');
      expect(item['quantity'], 2.0);
      expect(item['size'], 'كبير');
      expect((item['addOns'] as List).single['name'], 'جبنة');

      final customers = await db.getCustomers();
      expect(customers.single['name'], 'أحمد');
      expect((customers.single['addresses'] as List).length, 2);
      expect((customers.single['addresses'] as List).first['area'], 'المعادي');

      final areas = await db.getDeliveryAreas();
      expect(areas.map((a) => a['name']), ['المعادي', 'حلوان']);
      expect(areas.last['fee'], 30.0);
    } finally {
      await db.close();
    }
  });

  test('upgrades a phase-1 (v1) database that still holds JSON in kv',
      () async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    final v1 = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) => db.execute(
          'CREATE TABLE kv (key TEXT PRIMARY KEY, type TEXT NOT NULL, value TEXT)',
        ),
      ),
    );
    await v1.insert('kv', {
      'key': '__migrated_from_shared_prefs__',
      'type': 'bool',
      'value': '1',
    });
    await v1.insert('kv', {
      'key': 'cashier_orders',
      'type': 'stringList',
      'value': jsonEncode([jsonEncode(_order(7, '2026-09-28T12:00:00.000'))]),
    });
    await v1.insert('kv', {
      'key': 'restaurant_areas',
      'type': 'stringList',
      'value': jsonEncode([jsonEncode({'name': 'الزمالك', 'fee': 40})]),
    });
    await v1.close();

    final db = await AppDb.openAt(dbPath);
    try {
      expect((await db.getOrders()).single['number'], 7);
      expect((await db.getDeliveryAreas()).single['fee'], 40.0);
      expect(db.containsKey('cashier_orders'), isFalse);
    } finally {
      await db.close();
    }
  });

  test('orders with a repeated number but different time are both kept',
      () async {
    SharedPreferences.setMockInitialValues({});
    final db = await AppDb.openAt(dbPath);
    try {
      await db.saveOrder(_order(1, '2026-09-01T10:00:00.000'));
      await db.saveOrder(_order(1, '2026-09-20T10:00:00.000'));
      expect((await db.getOrders()).length, 2);
    } finally {
      await db.close();
    }
  });

  test('editing an order updates it in place; delete cascades to items',
      () async {
    SharedPreferences.setMockInitialValues({});
    final db = await AppDb.openAt(dbPath);
    try {
      const at = '2026-09-29T10:00:00.000';
      await db.saveOrder(_order(10, at));
      final edited = _order(10, at, total: 250)
        ..['customerName'] = 'محمود'
        ..['items'] = [
          {'name': 'بيتزا', 'price': 125.0, 'quantity': 2.0, 'addOns': []},
        ];
      await db.saveOrder(edited);

      final orders = await db.getOrders();
      expect(orders.length, 1);
      expect(orders.single['total'], 250.0);
      expect(orders.single['customerName'], 'محمود');
      expect((orders.single['items'] as List).single['name'], 'بيتزا');

      await db.deleteOrder(10, at);
      expect(await db.getOrders(), isEmpty);
      final leftover =
          await db.rawDb.rawQuery('SELECT COUNT(*) AS c FROM order_items');
      expect(leftover.first['c'], 0);
    } finally {
      await db.close();
    }
  });

  test('getOrdersForShift filters by shift', () async {
    SharedPreferences.setMockInitialValues({});
    final db = await AppDb.openAt(dbPath);
    try {
      await db.saveOrder(_order(1, '2026-09-29T09:00:00.000', shift: 'A'));
      await db.saveOrder(_order(2, '2026-09-29T10:00:00.000', shift: 'B'));
      await db.saveOrder(_order(3, '2026-09-29T11:00:00.000', shift: 'A'));
      final a = await db.getOrdersForShift('A');
      expect(a.map((o) => o['number']), [3, 1]);
      expect((a.first['items'] as List).length, 1);
    } finally {
      await db.close();
    }
  });

  test('migration is one-shot: reopening does not duplicate or re-import',
      () async {
    SharedPreferences.setMockInitialValues({
      'restaurant_name': 'الأولى',
      'cashier_orders': [jsonEncode(_order(1, '2026-09-29T09:00:00.000'))],
    });
    await (await AppDb.openAt(dbPath)).close();

    SharedPreferences.setMockInitialValues({
      'restaurant_name': 'الثانية',
      'cashier_orders': [jsonEncode(_order(2, '2026-09-29T10:00:00.000'))],
    });
    final db = await AppDb.openAt(dbPath);
    try {
      expect(db.getString('restaurant_name'), 'الأولى');
      expect((await db.getOrders()).map((o) => o['number']), [1]);
    } finally {
      await db.close();
    }
  });

  test('backup export/import round-trips and accepts the legacy format',
      () async {
    SharedPreferences.setMockInitialValues({});
    final db = await AppDb.openAt(dbPath);
    try {
      await db.setString('restaurant_name', 'قبل');
      await db.saveOrder(_order(1, '2026-09-29T09:00:00.000'));
      await db.saveCustomer({
        'phone': '0100',
        'name': 'سارة',
        'addresses': [
          {'name': 'ش 1', 'area': 'المعادي'},
        ],
      });
      await db.replaceAllDeliveryAreas([
        {'name': 'المعادي', 'fee': 25.0},
      ]);

      final snapshot = jsonDecode(jsonEncode(await db.exportSnapshot()))
          as Map<String, dynamic>;
      expect(snapshot['cashier_orders'], isA<List>());
      expect(snapshot.containsKey('__migrated_from_shared_prefs__'), isFalse);

      await db.clear();
      expect(await db.getOrders(), isEmpty);
      expect(await db.getCustomers(), isEmpty);
      expect(db.getString('restaurant_name'), isNull);

      await db.importSnapshot(snapshot);
      expect(db.getString('restaurant_name'), 'قبل');
      expect((await db.getOrders()).single['customerName'], 'أحمد');
      expect((await db.getCustomers()).single['name'], 'سارة');
      expect((await db.getDeliveryAreas()).single['fee'], 25.0);
    } finally {
      await db.close();
    }
  });

  test('clear() survives a reopen without re-importing SharedPreferences',
      () async {
    SharedPreferences.setMockInitialValues({
      'restaurant_name': 'قديم',
      'cashier_orders': [jsonEncode(_order(1, '2026-09-29T09:00:00.000'))],
    });
    final db = await AppDb.openAt(dbPath);
    await db.clear();
    await db.close();

    final reopened = await AppDb.openAt(dbPath);
    try {
      expect(reopened.getString('restaurant_name'), isNull);
      expect(await reopened.getOrders(), isEmpty);
    } finally {
      await reopened.close();
    }
  });

  test('upgrades a v2 database: orders gain service_fee (default 0), data intact',
      () async {
    SharedPreferences.setMockInitialValues({});
    await (await AppDb.openAt(dbPath)).close();
    // Turn the fresh v3 file into a genuine v2 one.
    final raw = await databaseFactoryFfi.openDatabase(dbPath);
    await raw.execute('ALTER TABLE orders DROP COLUMN service_fee');
    await raw.insert('orders', {
      'number': 5003,
      'created_at': '2026-09-29T12:00:00.000',
      'type': 'صالة',
      'total': 150.0,
      'delivery_fee': 0.0,
    });
    await raw.setVersion(2);
    await raw.close();

    final db = await AppDb.openAt(dbPath);
    try {
      final old = (await db.getOrders()).single;
      expect(old['number'], 5003);
      expect(old['total'], 150.0);
      expect(old['serviceFee'], 0.0, reason: 'existing rows default to 0');

      await db.saveOrder({
        ..._order(5004, '2026-09-29T13:00:00.000', total: 175),
        'type': 'صالة',
        'deliveryFee': 0.0,
        'serviceFee': 25.0,
      });
      final saved = (await db.getOrders()).firstWhere((o) => o['number'] == 5004);
      expect(saved['serviceFee'], 25.0, reason: 'the typed service charge is stored');
      expect(saved.containsKey('extra_json'), isFalse);
    } finally {
      await db.close();
    }
    final check = await databaseFactoryFfi.openDatabase(dbPath);
    expect(await check.getVersion(), 3);
    await check.close();
  });
}