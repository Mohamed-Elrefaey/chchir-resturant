import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// SQLite-backed drop-in replacement for [SharedPreferences]. Keeps the same
/// getter/setter API so the rest of the app doesn't need to change; underneath,
/// every read and write hits a real `.db` file that can also be extended with
/// normalized tables (orders, customers, ...) as we migrate call sites.
class AppDb {
  AppDb._(this._db);

  static AppDb? _instance;
  final Database _db;
  final Map<String, Object> _cache = {};

  static const String _kvTable = 'kv';
  static const String _migrationFlag = '__migrated_from_shared_prefs__';

  static Future<AppDb> getInstance() async {
    final existing = _instance;
    if (existing != null) return existing;
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return _instance = await _open(p.join(dir.path, 'resto_pos.db'));
  }

  @visibleForTesting
  static Future<AppDb> openAt(String path) => _open(path);

  @visibleForTesting
  static set instanceForTesting(AppDb? db) => _instance = db;

  @visibleForTesting
  Future<void> close() => _db.close();

  static Future<AppDb> _open(String path) async {
    sqfliteFfiInit();
    final factory = databaseFactoryFfi;
    final db = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 3,
        onCreate: (db, version) async {
          await _createSchema(db);
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) await _createRelationalSchema(db);
          // v2 -> v3: dine-in service charge. A v1 upgrade already got it from
          // _createRelationalSchema above.
          if (oldVersion == 2) {
            await db.execute(
                'ALTER TABLE orders ADD COLUMN service_fee REAL NOT NULL DEFAULT 0');
          }
        },
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
      ),
    );
    final instance = AppDb._(db);
    await instance._loadCache();
    await instance._migrateFromSharedPrefsOnce();
    await instance._migrateJsonKeysToTables();
    return instance;
  }

  static Future<void> _createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE $_kvTable (
        key TEXT PRIMARY KEY,
        type TEXT NOT NULL,
        value TEXT
      )
    ''');
    await _createRelationalSchema(db);
  }

  static Future<void> _createRelationalSchema(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS orders (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        number INTEGER NOT NULL,
        created_at TEXT NOT NULL,
        type TEXT NOT NULL,
        total REAL NOT NULL DEFAULT 0,
        delivery_fee REAL NOT NULL DEFAULT 0,
        service_fee REAL NOT NULL DEFAULT 0,
        delivery_area TEXT NOT NULL DEFAULT '',
        cashier TEXT NOT NULL DEFAULT '',
        shift_started_at TEXT,
        note TEXT NOT NULL DEFAULT '',
        customer_phone TEXT NOT NULL DEFAULT '',
        customer_name TEXT NOT NULL DEFAULT '',
        customer_address TEXT NOT NULL DEFAULT '',
        customer_area TEXT NOT NULL DEFAULT '',
        extra_json TEXT,
        UNIQUE(number, created_at)
      )
    ''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_orders_created ON orders(created_at)');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_orders_shift ON orders(shift_started_at)');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS order_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        order_id INTEGER NOT NULL,
        position INTEGER NOT NULL,
        name TEXT NOT NULL,
        price REAL NOT NULL DEFAULT 0,
        quantity REAL NOT NULL DEFAULT 0,
        sold_by_weight INTEGER NOT NULL DEFAULT 0,
        note TEXT NOT NULL DEFAULT '',
        size TEXT NOT NULL DEFAULT '',
        addons_json TEXT NOT NULL DEFAULT '[]',
        FOREIGN KEY(order_id) REFERENCES orders(id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_order_items_order ON order_items(order_id)');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS customers (
        phone TEXT PRIMARY KEY,
        name TEXT NOT NULL DEFAULT ''
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS customer_addresses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        customer_phone TEXT NOT NULL,
        position INTEGER NOT NULL,
        name TEXT NOT NULL DEFAULT '',
        area TEXT NOT NULL DEFAULT '',
        FOREIGN KEY(customer_phone) REFERENCES customers(phone) ON DELETE CASCADE
      )
    ''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_customer_addresses_phone ON customer_addresses(customer_phone)');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS delivery_areas (
        name TEXT PRIMARY KEY,
        fee REAL NOT NULL DEFAULT 0,
        position INTEGER NOT NULL DEFAULT 0
      )
    ''');
  }

  Future<void> _migrateJsonKeysToTables() async {
    // Once the kv payloads have been unpacked into normalized tables we delete
    // the source key so the two never diverge.
    await _migrateOrdersFromKv();
    await _migrateCustomersFromKv();
    await _migrateDeliveryAreasFromKv();
  }

  Future<void> _migrateOrdersFromKv() async {
    final raw = safeStringList('cashier_orders');
    if (raw == null || raw.isEmpty) {
      await remove('cashier_orders');
      return;
    }
    final existing = await _db.rawQuery('SELECT COUNT(*) AS c FROM orders');
    if ((existing.first['c'] as int) > 0) {
      await remove('cashier_orders');
      return;
    }
    await _db.transaction((txn) async {
      for (final entry in raw) {
        Map<String, dynamic> map;
        try {
          map = jsonDecode(entry) as Map<String, dynamic>;
        } catch (_) {
          continue;
        }
        await _upsertOrder(txn, map);
      }
    });
    await remove('cashier_orders');
  }

  Future<void> _migrateCustomersFromKv() async {
    final raw = safeStringList('restaurant_customers');
    if (raw == null || raw.isEmpty) {
      await remove('restaurant_customers');
      return;
    }
    final existing = await _db.rawQuery('SELECT COUNT(*) AS c FROM customers');
    if ((existing.first['c'] as int) > 0) {
      await remove('restaurant_customers');
      return;
    }
    final batch = _db.batch();
    for (final entry in raw) {
      try {
        final map = jsonDecode(entry) as Map<String, dynamic>;
        _customerInsertOps(batch, map);
      } catch (_) {}
    }
    await batch.commit(noResult: true);
    await remove('restaurant_customers');
  }

  Future<void> _migrateDeliveryAreasFromKv() async {
    final raw = safeStringList('restaurant_areas');
    if (raw == null || raw.isEmpty) {
      await remove('restaurant_areas');
      return;
    }
    final existing =
        await _db.rawQuery('SELECT COUNT(*) AS c FROM delivery_areas');
    if ((existing.first['c'] as int) > 0) {
      await remove('restaurant_areas');
      return;
    }
    final batch = _db.batch();
    var position = 0;
    for (final entry in raw) {
      try {
        final map = jsonDecode(entry) as Map<String, dynamic>;
        batch.insert(
          'delivery_areas',
          {
            'name': (map['name'] as String?) ?? '',
            'fee': (map['fee'] as num?)?.toDouble() ?? 0,
            'position': position++,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      } catch (_) {}
    }
    await batch.commit(noResult: true);
    await remove('restaurant_areas');
  }

  // --- Relational writes ---------------------------------------------------

  static const _orderKnownKeys = {
    'number',
    'createdAt',
    'type',
    'total',
    'deliveryFee',
    'serviceFee',
    'deliveryArea',
    'cashier',
    'shiftStartedAt',
    'note',
    'customerPhone',
    'customerName',
    'customerAddress',
    'customerArea',
    'items',
  };

  Future<void> _upsertOrder(
    DatabaseExecutor txn,
    Map<String, dynamic> map,
  ) async {
    final number = (map['number'] as num?)?.toInt();
    if (number == null) return;
    final createdAt = (map['createdAt'] as String?) ?? '';
    final extras = <String, dynamic>{};
    map.forEach((key, value) {
      if (!_orderKnownKeys.contains(key)) extras[key] = value;
    });
    final values = <String, Object?>{
        'number': number,
        'created_at': createdAt,
        'type': (map['type'] as String?) ?? '',
        'total': (map['total'] as num?)?.toDouble() ?? 0,
        'delivery_fee': (map['deliveryFee'] as num?)?.toDouble() ?? 0,
        'service_fee': (map['serviceFee'] as num?)?.toDouble() ?? 0,
        'delivery_area': (map['deliveryArea'] as String?) ?? '',
        'cashier': (map['cashier'] as String?) ?? '',
        'shift_started_at': map['shiftStartedAt'] as String?,
        'note': (map['note'] as String?) ?? '',
        'customer_phone': (map['customerPhone'] as String?) ?? '',
        'customer_name': (map['customerName'] as String?) ?? '',
        'customer_address': (map['customerAddress'] as String?) ?? '',
        'customer_area': (map['customerArea'] as String?) ?? '',
        'extra_json': extras.isEmpty ? null : jsonEncode(extras),
    };
    final existing = await txn.query(
      'orders',
      columns: ['id'],
      where: 'number = ? AND created_at = ?',
      whereArgs: [number, createdAt],
    );
    final int orderId;
    if (existing.isEmpty) {
      orderId = await txn.insert('orders', values);
    } else {
      orderId = existing.first['id'] as int;
      await txn.update('orders', values, where: 'id = ?', whereArgs: [orderId]);
      await txn.delete('order_items', where: 'order_id = ?', whereArgs: [orderId]);
    }
    final items = (map['items'] as List?) ?? const [];
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      if (it is! Map) continue;
      await txn.insert('order_items', {
        'order_id': orderId,
        'position': i,
        'name': (it['name'] as String?) ?? '',
        'price': (it['price'] as num?)?.toDouble() ?? 0,
        'quantity': (it['quantity'] as num?)?.toDouble() ?? 0,
        'sold_by_weight': (it['soldByWeight'] as bool? ?? false) ? 1 : 0,
        'note': (it['note'] as String?) ?? '',
        'size': (it['size'] as String?) ?? '',
        'addons_json': jsonEncode(it['addOns'] ?? const []),
      });
    }
  }

  void _customerInsertOps(Batch batch, Map<String, dynamic> map) {
    final phone = (map['phone'] as String?) ?? '';
    if (phone.isEmpty) return;
    batch.insert(
      'customers',
      {'phone': phone, 'name': (map['name'] as String?) ?? ''},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    batch.delete('customer_addresses',
        where: 'customer_phone = ?', whereArgs: [phone]);
    final addresses = (map['addresses'] as List?) ?? const [];
    for (var i = 0; i < addresses.length; i++) {
      final a = addresses[i];
      if (a is! Map) continue;
      batch.insert('customer_addresses', {
        'customer_phone': phone,
        'position': i,
        'name': (a['name'] as String?) ?? '',
        'area': (a['area'] as String?) ?? '',
      });
    }
  }

  // --- Order API -----------------------------------------------------------

  /// Returns orders newest-first, in the same map shape the app already
  /// consumes (previously decoded from `cashier_orders` JSON strings).
  Future<List<Map<String, dynamic>>> getOrders({
    int? limit,
    String? shiftStartedAt,
  }) async {
    final where = shiftStartedAt == null ? null : 'shift_started_at = ?';
    final whereArgs = shiftStartedAt == null ? null : [shiftStartedAt];
    final rows = await _db.query(
      'orders',
      where: where,
      whereArgs: whereArgs,
      orderBy: 'created_at DESC, number DESC',
      limit: limit,
    );
    if (rows.isEmpty) return [];
    final itemRows = await _db.rawQuery(
      'SELECT order_items.* FROM order_items '
      'JOIN (SELECT id FROM orders'
      '${where != null ? ' WHERE $where' : ''}'
      ' ORDER BY created_at DESC, number DESC'
      '${limit != null ? ' LIMIT ${limit.toInt()}' : ''}) o '
      'ON o.id = order_items.order_id '
      'ORDER BY order_items.order_id, order_items.position',
      whereArgs,
    );
    final itemsByOrder = <int, List<Map<String, dynamic>>>{};
    for (final row in itemRows) {
      final orderId = row['order_id'] as int;
      final list = itemsByOrder.putIfAbsent(orderId, () => []);
      list.add({
        'name': row['name'],
        'price': row['price'],
        'quantity': row['quantity'],
        'soldByWeight': (row['sold_by_weight'] as int) == 1,
        'addOns': jsonDecode(row['addons_json'] as String? ?? '[]'),
        'note': row['note'],
        'size': row['size'],
      });
    }
    return rows.map((row) => _orderRowToMap(row, itemsByOrder)).toList();
  }

  Map<String, dynamic> _orderRowToMap(
    Map<String, Object?> row,
    Map<int, List<Map<String, dynamic>>> itemsByOrder,
  ) {
    final id = row['id'] as int;
    final extraRaw = row['extra_json'] as String?;
    final extras = <String, dynamic>{};
    if (extraRaw != null && extraRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(extraRaw);
        if (decoded is Map) extras.addAll(Map<String, dynamic>.from(decoded));
      } catch (_) {}
    }
    return {
      ...extras,
      'number': row['number'],
      'createdAt': row['created_at'],
      'type': row['type'],
      'total': row['total'],
      'deliveryFee': row['delivery_fee'],
      'serviceFee': row['service_fee'],
      'deliveryArea': row['delivery_area'],
      'cashier': row['cashier'],
      'shiftStartedAt': row['shift_started_at'],
      'note': row['note'],
      'customerPhone': row['customer_phone'],
      'customerName': row['customer_name'],
      'customerAddress': row['customer_address'],
      'customerArea': row['customer_area'],
      'items': itemsByOrder[id] ?? const <Map<String, dynamic>>[],
    };
  }

  /// Orders belonging to one shift, newest first.
  Future<List<Map<String, dynamic>>> getOrdersForShift(String shiftKey) =>
      getOrders(shiftStartedAt: shiftKey);

  Future<void> saveOrder(Map<String, dynamic> order) =>
      _db.transaction((txn) => _upsertOrder(txn, order));

  Future<void> deleteOrder(int number, String createdAt) async {
    await _db.delete(
      'orders',
      where: 'number = ? AND created_at = ?',
      whereArgs: [number, createdAt],
    );
  }

  Future<void> replaceAllOrders(List<Map<String, dynamic>> orders) =>
      _db.transaction((txn) async {
        await txn.delete('order_items');
        await txn.delete('orders');
        for (final order in orders) {
          await _upsertOrder(txn, order);
        }
      });

  // --- Customer API --------------------------------------------------------

  Future<List<Map<String, dynamic>>> getCustomers() async {
    final rows = await _db.query('customers', orderBy: 'name');
    final phones = rows.map((r) => r['phone']).toList();
    if (phones.isEmpty) return [];
    final placeholders = List.filled(phones.length, '?').join(',');
    final addressRows = await _db.rawQuery(
      'SELECT * FROM customer_addresses WHERE customer_phone IN ($placeholders) '
      'ORDER BY customer_phone, position',
      phones,
    );
    final byPhone = <String, List<Map<String, dynamic>>>{};
    for (final row in addressRows) {
      final phone = row['customer_phone'] as String;
      byPhone.putIfAbsent(phone, () => []).add({
        'name': row['name'],
        'area': row['area'],
      });
    }
    return rows
        .map((row) => {
              'phone': row['phone'],
              'name': row['name'],
              'addresses': byPhone[row['phone']] ?? const [],
            })
        .toList();
  }

  Future<void> saveCustomer(Map<String, dynamic> customer) async {
    final batch = _db.batch();
    _customerInsertOps(batch, customer);
    await batch.commit(noResult: true);
  }

  Future<void> deleteCustomer(String phone) async {
    await _db.delete('customers', where: 'phone = ?', whereArgs: [phone]);
  }

  Future<void> replaceAllCustomers(
      List<Map<String, dynamic>> customers) async {
    final batch = _db.batch();
    batch.delete('customer_addresses');
    batch.delete('customers');
    for (final c in customers) {
      _customerInsertOps(batch, c);
    }
    await batch.commit(noResult: true);
  }

  // --- Delivery area API ---------------------------------------------------

  Future<List<Map<String, dynamic>>> getDeliveryAreas() async {
    final rows = await _db.query('delivery_areas', orderBy: 'position, name');
    return rows
        .map((row) => {'name': row['name'], 'fee': row['fee']})
        .toList();
  }

  Future<void> saveDeliveryArea(String name, double fee) async {
    final existing = await _db
        .query('delivery_areas', where: 'name = ?', whereArgs: [name]);
    if (existing.isEmpty) {
      final maxRow =
          await _db.rawQuery('SELECT MAX(position) AS m FROM delivery_areas');
      final nextPos = (maxRow.first['m'] as int?) ?? -1;
      await _db.insert('delivery_areas', {
        'name': name,
        'fee': fee,
        'position': nextPos + 1,
      });
    } else {
      await _db.update('delivery_areas', {'fee': fee},
          where: 'name = ?', whereArgs: [name]);
    }
  }

  Future<void> deleteDeliveryArea(String name) async {
    await _db.delete('delivery_areas', where: 'name = ?', whereArgs: [name]);
  }

  Future<void> replaceAllDeliveryAreas(
      List<Map<String, dynamic>> areas) async {
    final batch = _db.batch();
    batch.delete('delivery_areas');
    for (var i = 0; i < areas.length; i++) {
      final a = areas[i];
      batch.insert('delivery_areas', {
        'name': (a['name'] as String?) ?? '',
        'fee': (a['fee'] as num?)?.toDouble() ?? 0,
        'position': i,
      });
    }
    await batch.commit(noResult: true);
  }

  Future<void> _loadCache() async {
    final rows = await _db.query(_kvTable);
    for (final row in rows) {
      final key = row['key'] as String;
      final type = row['type'] as String;
      final raw = row['value'] as String?;
      final decoded = _decode(type, raw);
      if (decoded != null) _cache[key] = decoded;
    }
  }

  Future<void> _migrateFromSharedPrefsOnce() async {
    if (_cache.containsKey(_migrationFlag)) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final keys = prefs.getKeys();
      if (keys.isEmpty) {
        await _write(_migrationFlag, true);
        return;
      }
      final batch = _db.batch();
      for (final key in keys) {
        final value = prefs.get(key);
        if (value == null) continue;
        final (type, encoded) = _encode(value);
        if (type == null) continue;
        batch.insert(
          _kvTable,
          {'key': key, 'type': type, 'value': encoded},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      batch.insert(
        _kvTable,
        {'key': _migrationFlag, 'type': 'bool', 'value': '1'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await batch.commit(noResult: true);
      _cache.clear();
      await _loadCache();
    } catch (_) {
      // Leave the flag unset so the next launch retries; marking it here would
      // strand the user's old data permanently.
    }
  }

  (String?, String?) _encode(Object value) {
    if (value is String) return ('string', value);
    if (value is int) return ('int', value.toString());
    if (value is bool) return ('bool', value ? '1' : '0');
    if (value is double) return ('double', value.toString());
    if (value is List) {
      return ('stringList', jsonEncode(value.map((e) => e.toString()).toList()));
    }
    return (null, null);
  }

  Object? _decode(String type, String? raw) {
    if (raw == null) return null;
    switch (type) {
      case 'string':
        return raw;
      case 'int':
        return int.tryParse(raw);
      case 'bool':
        return raw == '1' || raw.toLowerCase() == 'true';
      case 'double':
        return double.tryParse(raw);
      case 'stringList':
        try {
          final decoded = jsonDecode(raw);
          if (decoded is List) return decoded.map((e) => e.toString()).toList();
        } catch (_) {}
        return <String>[];
    }
    return null;
  }

  Future<bool> _write(String key, Object value) async {
    final (type, encoded) = _encode(value);
    if (type == null) return false;
    await _db.insert(
      _kvTable,
      {'key': key, 'type': type, 'value': encoded},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _cache[key] = value;
    return true;
  }

  // --- SharedPreferences-compatible API ------------------------------------

  Object? get(String key) => _cache[key];

  String? getString(String key) {
    final value = _cache[key];
    return value is String ? value : null;
  }

  int? getInt(String key) {
    final value = _cache[key];
    return value is int ? value : null;
  }

  bool? getBool(String key) {
    final value = _cache[key];
    return value is bool ? value : null;
  }

  double? getDouble(String key) {
    final value = _cache[key];
    return value is double ? value : null;
  }

  List<String>? getStringList(String key) {
    final value = _cache[key];
    return value is List<String> ? value : null;
  }

  Set<String> getKeys() =>
      _cache.keys.where((k) => k != _migrationFlag).toSet();

  bool containsKey(String key) => _cache.containsKey(key);

  Future<bool> setString(String key, String value) => _write(key, value);
  Future<bool> setInt(String key, int value) => _write(key, value);
  Future<bool> setBool(String key, bool value) => _write(key, value);
  Future<bool> setDouble(String key, double value) => _write(key, value);
  Future<bool> setStringList(String key, List<String> value) =>
      _write(key, value);

  Future<bool> remove(String key) async {
    await _db.delete(_kvTable, where: 'key = ?', whereArgs: [key]);
    _cache.remove(key);
    return true;
  }

  Future<bool> clear() async {
    await _db.transaction((txn) async {
      await txn.delete(_kvTable);
      await txn.delete('order_items');
      await txn.delete('orders');
      await txn.delete('customer_addresses');
      await txn.delete('customers');
      await txn.delete('delivery_areas');
      // Keep the one-shot flag so a wiped DB isn't refilled from stale prefs.
      await txn.insert(_kvTable, {
        'key': _migrationFlag,
        'type': 'bool',
        'value': '1',
      });
    });
    _cache
      ..clear()
      ..[_migrationFlag] = true;
    return true;
  }

  static const _tableBackedKeys = {
    'cashier_orders',
    'restaurant_customers',
    'restaurant_areas',
  };

  /// Full snapshot in the legacy backup shape: table data is re-emitted under
  /// its old key as a list of JSON strings, so backup files stay compatible in
  /// both directions.
  Future<Map<String, dynamic>> exportSnapshot() async => {
    for (final key in getKeys()) key: get(key),
    'cashier_orders': (await getOrders()).map(jsonEncode).toList(),
    'restaurant_customers': (await getCustomers()).map(jsonEncode).toList(),
    'restaurant_areas': (await getDeliveryAreas()).map(jsonEncode).toList(),
  };

  List<Map<String, dynamic>> _decodeJsonList(Object? value) {
    if (value is! List) return const [];
    final result = <Map<String, dynamic>>[];
    for (final entry in value) {
      try {
        final decoded = entry is String ? jsonDecode(entry) : entry;
        if (decoded is Map) result.add(Map<String, dynamic>.from(decoded));
      } catch (_) {}
    }
    return result;
  }

  /// Replaces all data with [data]. Throws [FormatException] on an unsupported
  /// value type; callers are expected to roll back via [exportSnapshot].
  Future<void> importSnapshot(Map<String, dynamic> data) async {
    await clear();
    for (final entry in data.entries) {
      if (_tableBackedKeys.contains(entry.key)) continue;
      final value = entry.value;
      if (value is String) {
        await setString(entry.key, value);
      } else if (value is bool) {
        await setBool(entry.key, value);
      } else if (value is int) {
        await setInt(entry.key, value);
      } else if (value is double) {
        await setDouble(entry.key, value);
      } else if (value is List && value.every((item) => item is String)) {
        await setStringList(entry.key, value.cast<String>());
      } else {
        throw FormatException('نوع بيانات غير مدعوم في المفتاح ${entry.key}');
      }
    }
    await replaceAllOrders(_decodeJsonList(data['cashier_orders']));
    await replaceAllCustomers(_decodeJsonList(data['restaurant_customers']));
    await replaceAllDeliveryAreas(_decodeJsonList(data['restaurant_areas']));
  }

  Database get rawDb => _db;

  Future<String> databasePath() async {
    final dir = await getApplicationSupportDirectory();
    return p.join(dir.path, 'resto_pos.db');
  }
}

/// Same type-tolerant readers the app used with `SharedPreferences`, kept as
/// extension methods so existing call sites (`prefs.safeString(...)` etc.) keep
/// working unchanged.
extension SafeAppDb on AppDb {
  List<String>? safeStringList(String key) {
    final value = get(key);
    if (value == null) return null;
    if (value is List) return value.map((e) => e.toString()).toList();
    if (value is String) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is List) {
          return decoded.map((e) => e is String ? e : jsonEncode(e)).toList();
        }
      } catch (_) {}
      return value.trim().isEmpty ? <String>[] : [value];
    }
    return null;
  }

  String? safeString(String key) {
    final value = get(key);
    if (value == null) return null;
    return value is String ? value : value.toString();
  }

  int? safeInt(String key) {
    final value = get(key);
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }
}
