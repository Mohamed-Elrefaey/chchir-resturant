import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart' as fp;
import 'package:excel/excel.dart' hide Border;
import 'package:intl/intl.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:window_manager/window_manager.dart';

import 'db.dart';

const _background = Color(0xFF081827);
const _surfaceLow = Color(0xFF101F2E);
const _surface = Color(0xFF142433);
const _surfaceHigh = Color(0xFF1A2B3D);
const _surfaceHighest = Color(0xFF2D343E);
const _outline = Color(0xFF465568);
const _primary = Color(0xFFF58220);
const _primaryContainer = Color(0xFFFFB27F);
const _muted = Color(0xFF94A3B8);
const _danger = Color(0xFFFFAAA6);

/// True when the app is built with --dart-define=DEMO_MODE=true.
const bool _demoMode = bool.fromEnvironment('DEMO_MODE');

Duration _programClockOffset = Duration.zero;
DateTime _appNow() => DateTime.now().add(_programClockOffset);

MemoryImage? _decodeMemoryImage(String? encoded) {
  if (encoded == null || encoded.isEmpty) return null;
  try {
    return MemoryImage(base64Decode(encoded));
  } catch (_) {
    return null;
  }
}

/// Decodes JSON-object entries, skipping any corrupted one so a single bad
/// record can't blank out an entire screen.
List<Map<String, dynamic>> _decodeMaps(List<String>? raw) {
  final result = <Map<String, dynamic>>[];
  for (final value in raw ?? const <String>[]) {
    try {
      final decoded = jsonDecode(value);
      if (decoded is Map) result.add(Map<String, dynamic>.from(decoded));
    } catch (_) {}
  }
  return result;
}

List<String> _savedPhoneNumbers(AppDb prefs) {
  final saved = prefs.safeStringList('restaurant_phone_numbers');
  if (saved != null)
    return saved.where((value) => value.trim().isNotEmpty).toList();
  final legacy = prefs.safeString('restaurant_phones') ?? '';
  return legacy
      .split(RegExp(r'[/,،\n]+'))
      .map((value) => value.trim())
      .where((value) => value.isNotEmpty)
      .toList();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('en');
  if (Platform.isWindows) {
    await windowManager.ensureInitialized();
    await windowManager.setMinimumSize(const Size(1100, 720));
    await windowManager.setTitle('RestoPOS');
    await windowManager.waitUntilReadyToShow(null, () async {
      await windowManager.maximize();
      await windowManager.show();
      await windowManager.focus();
    });
  }
  runApp(const CashierApp());
}

ThemeData buildAppTheme() {
  // fromSeed derives the container surfaces from the orange seed, which renders
  // cards and dialogs brown against the navy UI; pin them to the palette.
  final scheme = ColorScheme.fromSeed(
    seedColor: _primary,
    brightness: Brightness.dark,
    surface: _background,
    surfaceContainerLowest: _background,
    surfaceContainerLow: _surfaceLow,
    surfaceContainer: _surface,
    surfaceContainerHigh: _surfaceHigh,
    surfaceContainerHighest: _surfaceHighest,
    outline: _outline,
    outlineVariant: _outline,
    onSurfaceVariant: _muted,
    // Tonal buttons/chips use secondaryContainer, which fromSeed also derives
    // brown from the orange seed.
    secondaryContainer: _surfaceHighest,
    onSecondaryContainer: const Color(0xFFE2E8F0),
  );
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    scaffoldBackgroundColor: _background,
    fontFamily: 'Cairo',
    dividerColor: _outline,
    cardTheme: CardThemeData(
      color: _surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: _outline),
      ),
    ),
    // M3 defaults trailing text to labelSmall (11px), too small for prices.
    listTileTheme: ListTileThemeData(
      leadingAndTrailingTextStyle: TextStyle(
        fontFamily: 'Cairo',
        fontSize: 15,
        color: scheme.onSurface,
      ),
    ),
    // M3's disabled label (onSurface @ 0.38) measured 2.8:1 on dialogs.
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.6),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: _surfaceLow,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: _surfaceHigh,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
    ),
  );
}

class CashierApp extends StatelessWidget {
  const CashierApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'RestoPOS',
      theme: buildAppTheme(),
      home: const Directionality(
        textDirection: ui.TextDirection.rtl,
        child: CashierScreen(),
      ),
    );
  }
}

enum OrderType { takeaway, dineIn, delivery }

extension OrderTypeLabel on OrderType {
  String get label => switch (this) {
    OrderType.takeaway => 'تيك أواي',
    OrderType.dineIn => 'صالة',
    OrderType.delivery => 'توصيل',
  };

  IconData get icon => switch (this) {
    OrderType.takeaway => Icons.takeout_dining,
    OrderType.dineIn => Icons.chair_alt,
    OrderType.delivery => Icons.delivery_dining,
  };
}

class ProductSize {
  const ProductSize({required this.name, required this.price});
  final String name;
  final double price;
  Map<String, dynamic> toJson() => {'name': name, 'price': price};
  factory ProductSize.fromJson(Map<String, dynamic> json) => ProductSize(
    name: json['name'] as String? ?? '',
    price: (json['price'] as num?)?.toDouble() ?? 0,
  );
}

class Product {
  const Product(
    this.id,
    this.name,
    this.description,
    this.category,
    this.price,
    this.icon, {
    this.soldByWeight = false,
    this.sizes = const [],
    this.imageBase64,
  });
  final int id;
  final String name;
  final String description;
  final String category;
  final double price;
  final IconData icon;
  final bool soldByWeight;
  final List<ProductSize> sizes;
  final String? imageBase64;

  bool get hasSizes => sizes.isNotEmpty;

  double priceForSize(String? sizeName) {
    if (sizeName == null || sizes.isEmpty) return price;
    for (final s in sizes) {
      if (s.name == sizeName) return s.price;
    }
    return price;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'description': description,
    'category': category,
    'price': price,
    'soldByWeight': soldByWeight,
    'sizes': sizes.map((s) => s.toJson()).toList(),
    if (imageBase64 != null) 'imageBase64': imageBase64,
  };

  factory Product.fromJson(Map<String, dynamic> json) {
    final category = json['category'] as String;
    final sizesRaw = json['sizes'] as List<dynamic>?;
    final sizes =
        sizesRaw
            ?.map((s) => ProductSize.fromJson(s as Map<String, dynamic>))
            .toList() ??
        [];
    return Product(
      (json['id'] as num).toInt(),
      json['name'] as String,
      json['description'] as String? ?? '',
      category,
      (json['price'] as num).toDouble(),
      _iconForCategory(category),
      soldByWeight: json['soldByWeight'] as bool? ?? false,
      sizes: sizes,
      imageBase64: json['imageBase64'] as String?,
    );
  }
}

IconData _iconForCategory(String category) => switch (category) {
  'برجر' => Icons.lunch_dining,
  'بيتزا' => Icons.local_pizza,
  'وجبات' => Icons.restaurant,
  'مشروبات' => Icons.local_drink,
  'إضافات' => Icons.tapas,
  _ => Icons.fastfood,
};

class CartLine {
  CartLine(
    this.product, {
    this.quantity = 1,
    List<AddOn>? addOns,
    this.note = '',
    this.selectedSize,
  }) : addOns = addOns ?? [];
  final Product product;
  double quantity;
  final List<AddOn> addOns;
  String note;
  final String? selectedSize;

  double get effectivePrice => product.priceForSize(selectedSize);
  double get total =>
      effectivePrice * quantity +
      addOns.fold(0, (sum, item) => sum + item.price);
  String get quantityLabel => product.soldByWeight
      ? quantity < 1
            ? '${(quantity * 1000).round()} جم'
            : '${quantity.toStringAsFixed(quantity == quantity.roundToDouble() ? 0 : 3)} كجم'
      : quantity.toStringAsFixed(0);
  String get sizeLabel => selectedSize != null ? ' ($selectedSize)' : '';
}

class AddOn {
  const AddOn(this.id, this.name, this.price);
  final int id;
  final String name;
  final double price;
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'price': price};
  factory AddOn.fromJson(Map<String, dynamic> json) => AddOn(
    (json['id'] as num).toInt(),
    json['name'] as String,
    (json['price'] as num).toDouble(),
  );
}

class CustomerAddress {
  const CustomerAddress({required this.name, required this.area});
  final String name;
  final String area;

  Map<String, dynamic> toJson() => {'name': name, 'area': area};
  factory CustomerAddress.fromJson(Map<String, dynamic> json) =>
      CustomerAddress(
        name: json['name'] as String? ?? '',
        area: json['area'] as String? ?? '',
      );
}

class Customer {
  const Customer({
    required this.phone,
    required this.name,
    this.addresses = const [],
  });
  final String phone;
  final String name;
  final List<CustomerAddress> addresses;

  String get defaultAddress => addresses.isNotEmpty ? addresses.first.name : '';
  String get defaultArea => addresses.isNotEmpty ? addresses.first.area : '';

  CustomerAddress? addressForArea(String area) {
    for (final a in addresses) {
      if (a.area == area) return a;
    }
    return null;
  }

  List<CustomerAddress> addressesForArea(String area) {
    return addresses.where((a) => a.area == area).toList();
  }

  Map<String, dynamic> toJson() => {
    'phone': phone,
    'name': name,
    'addresses': addresses.map((a) => a.toJson()).toList(),
  };
  factory Customer.fromJson(Map<String, dynamic> json) {
    final addressesRaw = json['addresses'] as List<dynamic>?;
    List<CustomerAddress> addrs;
    if (addressesRaw != null && addressesRaw.isNotEmpty) {
      addrs = addressesRaw
          .map((a) => CustomerAddress.fromJson(a as Map<String, dynamic>))
          .toList();
    } else {
      final address = json['address'] as String? ?? '';
      final area = json['area'] as String? ?? '';
      addrs = (address.isNotEmpty || area.isNotEmpty)
          ? [CustomerAddress(name: address, area: area)]
          : [];
    }
    return Customer(
      phone: json['phone'] as String? ?? '',
      name: json['name'] as String? ?? '',
      addresses: addrs,
    );
  }
}

class DeliveryArea {
  const DeliveryArea({required this.name, required this.fee});
  final String name;
  final double fee;

  Map<String, dynamic> toJson() => {'name': name, 'fee': fee};
  factory DeliveryArea.fromJson(Map<String, dynamic> json) => DeliveryArea(
    name: json['name'] as String? ?? '',
    fee: (json['fee'] as num?)?.toDouble() ?? 0,
  );
}

class CashierScreen extends StatefulWidget {
  const CashierScreen({super.key});

  @override
  State<CashierScreen> createState() => _CashierScreenState();
}

String _fmtPrice(double price) {
  if (price == price.truncateToDouble()) return price.toInt().toString();
  return price.toStringAsFixed(2);
}

class _CashierScreenState extends State<CashierScreen> {
  final _cart = <CartLine>[];
  final _search = TextEditingController();
  final _cashierName = TextEditingController();
  final _openingBalance = TextEditingController();
  final _orderNote = TextEditingController();
  final _customerPhone = TextEditingController();
  final _customerName = TextEditingController();
  final _customerAddress = TextEditingController();
  final _customerArea = TextEditingController();
  final _serviceFeeCtrl = TextEditingController();
  final _deliveryFeeCtrl = TextEditingController();
  double? _serviceOverride;
  double? _deliveryOverride;
  final _shiftFormKey = GlobalKey<FormState>();
  String _category = 'الكل';
  OrderType _orderType = OrderType.takeaway;
  int _orderNumber = 4920;
  bool _saving = false;
  bool _startingShift = false;
  bool _restoringShift = true;
  bool _takeawayCustomerAbsent = false;
  DateTime? _shiftStartedAt;
  double _shiftOpeningBalance = 0;
  Timer? _shiftTimer;
  List<Map<String, dynamic>> _printerConfigs = [];
  List<Product> _products = [];
  List<AddOn> _addOns = [];
  List<Customer> _customers = [];
  List<DeliveryArea> _areas = [];
  DeliveryArea? _selectedArea;
  Map<String, String> _categoryImages = {};
  final Map<String, MemoryImage> _imageProviderCache = {};
  bool _addingNewAddress = false;

  List<String> categories = ['الكل'];

  @override
  void initState() {
    super.initState();
    _restoreCounter();
    _restoreActiveShift();
    _restoreCatalog();
    _restorePrinter();
    _restoreProgramClock();
    _restoreCustomers();
    _search.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _shiftTimer?.cancel();
    _search.dispose();
    _cashierName.dispose();
    _openingBalance.dispose();
    _orderNote.dispose();
    _customerPhone.dispose();
    _customerName.dispose();
    _customerAddress.dispose();
    _customerArea.dispose();
    _serviceFeeCtrl.dispose();
    _deliveryFeeCtrl.dispose();
    super.dispose();
  }

  void _syncDeliveryFee() {
    if (_orderType != OrderType.delivery) {
      _deliveryOverride = null;
      _deliveryFeeCtrl.clear();
      return;
    }
    final fee = _selectedArea?.fee ?? 0;
    _deliveryOverride = fee;
    _deliveryFeeCtrl.text = fee == 0 ? '' : fee.toStringAsFixed(2);
  }

  void _syncServiceFee() {
    if (_orderType != OrderType.dineIn) {
      _serviceOverride = null;
      _serviceFeeCtrl.clear();
      return;
    }
    _serviceOverride ??= 0;
  }

  String _normalizePhone(String value) =>
      value.replaceAll(RegExp(r'[^0-9+]'), '');

  Future<void> _restoreCustomers() async {
    final prefs = await AppDb.getInstance();
    final customerRows = await prefs.getCustomers();
    final areaRows = await prefs.getDeliveryAreas();
    if (!mounted) return;
    setState(() {
      _customers = customerRows
          .map((value) => Customer.fromJson(value))
          .where((customer) => customer.phone.isNotEmpty)
          .toList();
      _areas = areaRows
          .map((value) => DeliveryArea.fromJson(value))
          .where((area) => area.name.isNotEmpty)
          .toList();
    });
  }

  Future<void> _saveCustomer(Customer customer) async {
    final index = _customers.indexWhere(
      (item) => _normalizePhone(item.phone) == _normalizePhone(customer.phone),
    );
    final existing = index < 0 ? null : _customers[index];
    List<CustomerAddress> mergedAddresses = List<CustomerAddress>.from(
      customer.addresses,
    );
    if (existing != null && customer.addresses.isEmpty) {
      mergedAddresses = List<CustomerAddress>.from(existing.addresses);
    } else if (existing != null) {
      for (final addr in existing.addresses) {
        final already = mergedAddresses.any(
          (a) => a.name == addr.name && a.area == addr.area,
        );
        if (!already) mergedAddresses.add(addr);
      }
    }
    final saved = Customer(
      phone: customer.phone,
      name: customer.name,
      addresses: mergedAddresses,
    );
    if (index < 0) {
      _customers.insert(0, saved);
    } else {
      _customers[index] = saved;
    }
    final prefs = await AppDb.getInstance();
    await prefs.saveCustomer(saved.toJson());
  }

  Future<void> _restoreActiveShift() async {
    final prefs = await AppDb.getInstance();
    final raw = prefs.safeString('active_cashier_shift');
    DateTime? startedAt;
    String cashier = '';
    double openingBalance = 0;
    if (raw != null) {
      try {
        final saved = jsonDecode(raw) as Map<String, dynamic>;
        startedAt = DateTime.tryParse(saved['startedAt'] as String? ?? '');
        cashier = saved['cashier'] as String? ?? '';
        openingBalance = (saved['openingBalance'] as num?)?.toDouble() ?? 0;
      } catch (_) {
        await prefs.remove('active_cashier_shift');
      }
    }
    if (!mounted) return;
    setState(() {
      _shiftStartedAt = startedAt;
      _shiftOpeningBalance = openingBalance;
      _cashierName.text = cashier;
      _openingBalance.text = startedAt == null
          ? ''
          : openingBalance.toStringAsFixed(2);
      _restoringShift = false;
    });
    if (startedAt != null) {
      _shiftTimer?.cancel();
      _shiftTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  Future<void> _startShift() async {
    if (_startingShift) return;
    if (!(_shiftFormKey.currentState?.validate() ?? false)) return;
    final balance = double.parse(
      _openingBalance.text.trim().replaceAll(',', '.'),
    );
    final startedAt = _appNow();
    final cashier = _cashierName.text.trim();
    setState(() => _startingShift = true);
    try {
      final prefs = await AppDb.getInstance();
      final saved = await prefs.setString(
        'active_cashier_shift',
        jsonEncode({
          'cashier': cashier,
          'openingBalance': balance,
          'startedAt': startedAt.toIso8601String(),
        }),
      );
      if (!saved) throw StateError('تعذر حفظ جلسة الشيفت');
      if (!mounted) return;
      setState(() {
        _shiftOpeningBalance = balance;
        _shiftStartedAt = startedAt;
        _startingShift = false;
      });
      _shiftTimer?.cancel();
      _shiftTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _startingShift = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('تعذر بدء وحفظ الشيفت: $error')));
    }
  }

  String get _shiftDuration {
    final startedAt = _shiftStartedAt;
    if (startedAt == null) return '00:00:00';
    final duration = _appNow().difference(startedAt);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(duration.inHours)}:${two(duration.inMinutes.remainder(60))}:${two(duration.inSeconds.remainder(60))}';
  }

  Future<void> _restoreCounter() async {
    final prefs = await AppDb.getInstance();
    if (!mounted) return;
    setState(() => _orderNumber = prefs.safeInt('next_order_number') ?? 4920);
  }

  Future<void> _restorePrinter() async {
    final prefs = await AppDb.getInstance();
    if (!mounted) return;
    final raw = prefs.safeStringList('printer_configs') ?? [];
    setState(() {
      _printerConfigs = raw
          .map((value) => jsonDecode(value) as Map<String, dynamic>)
          .toList();
      final legacy = prefs.safeString('selected_printer_url');
      if (_printerConfigs.isEmpty && legacy != null) {
        _printerConfigs = [
          {
            'url': legacy,
            'name': legacy,
            'printInvoice': true,
            'kitchenMode': 'none',
            'categories': <String>[],
          },
        ];
      }
    });
  }

  bool _printsInvoices(Map<String, dynamic> config) =>
      config['printInvoice'] == true || config['role'] == 'invoice';

  String _kitchenMode(Map<String, dynamic> config) {
    final mode = config['kitchenMode'] as String?;
    if (mode != null) return mode;
    if (config['role'] != 'kitchen') return 'none';
    final assigned = (config['categories'] as List<dynamic>? ?? [])
        .cast<String>();
    return assigned.isEmpty ? 'main' : 'categories';
  }

  Future<void> _restoreProgramClock() async {
    final prefs = await AppDb.getInstance();
    _programClockOffset = Duration(
      seconds: prefs.safeInt('program_clock_offset_seconds') ?? 0,
    );
  }

  Future<void> _restoreCatalog() async {
    final prefs = await AppDb.getInstance();
    final rawProducts = prefs.safeStringList('catalog_products');
    final savedCategories = prefs.safeStringList('catalog_categories');
    final rawAddOns = prefs.safeStringList('catalog_addons');
    final rawCatImages = prefs.safeString('catalog_category_images');
    if (!mounted) return;
    setState(() {
      if (rawProducts != null) {
        _products = rawProducts
            .map(
              (value) =>
                  Product.fromJson(jsonDecode(value) as Map<String, dynamic>),
            )
            .toList();
      }
      if (savedCategories != null) {
        categories = [
          'الكل',
          ...savedCategories.where((value) => value != 'الكل'),
        ];
      }
      if (rawAddOns != null) {
        _addOns = rawAddOns
            .map(
              (value) =>
                  AddOn.fromJson(jsonDecode(value) as Map<String, dynamic>),
            )
            .toList();
      }
      if (rawCatImages != null) {
        _categoryImages = Map<String, String>.from(
          jsonDecode(rawCatImages) as Map,
        );
        _imageProviderCache.clear();
      }
      if (!categories.contains(_category)) _category = 'الكل';
    });
  }

  Future<void> _saveCatalog(
    List<Product> products,
    List<String> updatedCategories,
  ) async {
    final prefs = await AppDb.getInstance();
    await prefs.setStringList(
      'catalog_products',
      products.map((product) => jsonEncode(product.toJson())).toList(),
    );
    await prefs.setStringList(
      'catalog_categories',
      updatedCategories.where((value) => value != 'الكل').toList(),
    );
    await prefs.setString(
      'catalog_category_images',
      jsonEncode(_categoryImages),
    );
    if (!mounted) return;
    setState(() {
      _products = List<Product>.of(products);
      categories = [
        'الكل',
        ...updatedCategories.where((value) => value != 'الكل'),
      ];
      if (!categories.contains(_category)) _category = 'الكل';
    });
  }

  Future<void> _saveAddOns(List<AddOn> addOns) async {
    final prefs = await AppDb.getInstance();
    await prefs.setStringList(
      'catalog_addons',
      addOns.map((item) => jsonEncode(item.toJson())).toList(),
    );
    if (mounted) setState(() => _addOns = List<AddOn>.of(addOns));
  }

  Future<void> _reloadSystemData() async {
    _shiftTimer?.cancel();
    setState(() {
      _restoringShift = true;
      _cart.clear();
      _products = [];
      _addOns = [];
      categories = ['الكل'];
      _category = 'الكل';
      _printerConfigs = [];
      _shiftStartedAt = null;
      _shiftOpeningBalance = 0;
    });
    await _restoreProgramClock();
    await _restoreCounter();
    await _restoreCatalog();
    await _restorePrinter();
    await _restoreActiveShift();
  }

  List<Product> get _filteredProducts {
    final query = _search.text.trim().toLowerCase();
    return _products.where((product) {
      final categoryMatches =
          _category == 'الكل' || product.category == _category;
      final searchMatches =
          query.isEmpty ||
          product.name.toLowerCase().contains(query) ||
          product.description.toLowerCase().contains(query);
      return categoryMatches && searchMatches;
    }).toList();
  }

  double get _subtotal => _cart.fold(0, (sum, line) => sum + line.total);
  double get _service =>
      _orderType == OrderType.dineIn ? (_serviceOverride ?? 0) : 0;
  double get _delivery => _orderType == OrderType.delivery
      ? (_deliveryOverride ?? _selectedArea?.fee ?? 0)
      : 0;
  double get _total => _subtotal + _service + _delivery;

  Future<void> _add(Product product) async {
    var amount = 1.0;
    String? selectedSize;
    if (product.hasSizes) {
      final chosen = await showDialog<({double amount, String size})>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, refresh) => AlertDialog(
            title: Text('اختر حجم ${product.name}'),
            content: SizedBox(
              width: 460,
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: product.sizes
                    .map(
                      (size) => FilledButton.tonal(
                        onPressed: () => Navigator.pop(context, (
                          amount: 1.0,
                          size: size.name,
                        )),
                        child: Text(
                          '${size.name}\n${_fmtPrice(size.price)} ج.م',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                    .toList(),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('إلغاء'),
              ),
            ],
          ),
        ),
      );
      if (chosen == null) return;
      selectedSize = chosen.size;
      amount = chosen.amount;
    }
    if (product.soldByWeight && !product.hasSizes) {
      final grams = TextEditingController();
      final selected = await showDialog<double>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, refresh) => AlertDialog(
            title: Text('اختر وزن ${product.name}'),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final preset in const [
                        (250, 'ربع كيلو'),
                        (500, 'نصف كيلو'),
                        (750, 'كيلو إلا ربع'),
                        (1000, 'كيلو'),
                      ])
                        FilledButton.tonal(
                          onPressed: () =>
                              Navigator.pop(context, preset.$1 / 1000),
                          child: Text(
                            '${preset.$2}\n${(product.priceForSize(selectedSize) * preset.$1 / 1000).toStringAsFixed(2)} ج.م',
                            textAlign: TextAlign.center,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: grams,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                    ],
                    decoration: const InputDecoration(
                      labelText: 'وزن مخصص بالجرام',
                      suffixText: 'جم',
                    ),
                    onChanged: (_) => refresh(() {}),
                  ),
                  if ((double.tryParse(grams.text.replaceAll(',', '.')) ?? 0) >
                      0)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                        'السعر: ${(product.priceForSize(selectedSize) * (double.parse(grams.text.replaceAll(',', '.')) / 1000)).toStringAsFixed(2)} ج.م',
                        style: const TextStyle(
                          color: _primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed:
                    (double.tryParse(grams.text.replaceAll(',', '.')) ?? 0) > 0
                    ? () => Navigator.pop(
                        context,
                        double.parse(grams.text.replaceAll(',', '.')) / 1000,
                      )
                    : null,
                child: const Text('إضافة الوزن'),
              ),
            ],
          ),
        ),
      );
      grams.dispose();
      if (selected == null) return;
      amount = selected;
    }
    setState(() {
      final index = _cart.indexWhere(
        (line) =>
            line.product.id == product.id && line.selectedSize == selectedSize,
      );
      if (index == -1) {
        _cart.add(
          CartLine(product, quantity: amount, selectedSize: selectedSize),
        );
      } else {
        _cart[index].quantity += amount;
      }
    });
  }

  void _changeQuantity(CartLine line, int delta) {
    setState(() {
      line.quantity += line.product.soldByWeight ? delta * .25 : delta;
      if (line.quantity <= 0) _cart.remove(line);
    });
  }

  Future<void> _editLineAddOns(CartLine line) async {
    final selected = line.addOns.map((item) => item.id).toSet();
    final result = await showDialog<Set<int>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: Text('إضافات ${line.product.name}'),
          content: SizedBox(
            width: 440,
            child: _addOns.isEmpty
                ? const Text('لا توجد إضافات. أضفها من لوحة الإدارة أولًا.')
                : ListView(
                    shrinkWrap: true,
                    children: _addOns
                        .map(
                          (item) => CheckboxListTile(
                            value: selected.contains(item.id),
                            title: Text(item.name),
                            subtitle: Text(
                              '${item.price.toStringAsFixed(2)} ج.م',
                            ),
                            onChanged: (checked) => refresh(
                              () => checked == true
                                  ? selected.add(item.id)
                                  : selected.remove(item.id),
                            ),
                          ),
                        )
                        .toList(),
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, selected),
              child: const Text('تطبيق الإضافات'),
            ),
          ],
        ),
      ),
    );
    if (result == null) return;
    setState(
      () => line.addOns
        ..clear()
        ..addAll(_addOns.where((item) => result.contains(item.id))),
    );
  }

  Future<void> _editLineNote(CartLine line) async {
    final controller = TextEditingController(text: line.note);
    final note = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('ملاحظة على ${line.product.name}'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 3,
          decoration: const InputDecoration(
            hintText: 'مثال: بدون بصل، زيادة تسوية...',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('حفظ الملاحظة'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (note != null) setState(() => line.note = note);
  }

  /// Picking an area resyncs the delivery fee from that area's default.
  Widget _buildAreaDropdown() => DropdownButtonFormField<String>(
    value: _selectedArea?.name.isNotEmpty == true ? _selectedArea!.name : null,
    decoration: const InputDecoration(
      labelText: 'المنطقة',
      prefixIcon: Icon(Icons.location_on_outlined),
      isDense: true,
      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    ),
    items: _areas
        .map(
          (area) => DropdownMenuItem(
            value: area.name,
            child: Text('${area.name} (${_fmtPrice(area.fee)} ج.م)'),
          ),
        )
        .toList(),
    onChanged: (value) {
      if (value == null) return;
      final area = _areas.firstWhere((a) => a.name == value);
      setState(() {
        _selectedArea = area;
        _customerArea.text = area.name;
        _syncDeliveryFee();
      });
    },
  );

  Widget _buildDeliveryAddressSection() {
    final phone = _normalizePhone(_customerPhone.text);
    final matches = _customers.where((c) => _normalizePhone(c.phone) == phone);
    final customer = matches.isNotEmpty ? matches.first : null;
    final allAddresses = customer?.addresses ?? [];
    final areaName = _selectedArea?.name ?? '';

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (allAddresses.isNotEmpty)
          DropdownButtonFormField<String>(
            value:
                _customerAddress.text.isNotEmpty &&
                    allAddresses.any((a) => a.name == _customerAddress.text)
                ? _customerAddress.text
                : null,
            decoration: const InputDecoration(
              labelText: 'العنوان المحفوظ',
              prefixIcon: Icon(Icons.home_outlined),
              isDense: true,
              contentPadding: EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 12,
              ),
            ),
            items: allAddresses.map((a) {
              final label =
                  '${a.name}${a.area.isNotEmpty ? ' (${a.area})' : ''}';
              return DropdownMenuItem(
                value: a.name,
                child: Text(label, overflow: TextOverflow.ellipsis),
              );
            }).toList(),
            onChanged: (value) {
              if (value == null) return;
              final addr = allAddresses.firstWhere((a) => a.name == value);
              final matchedArea = addr.area.isNotEmpty
                  ? _areas.where((a) => a.name == addr.area).firstOrNull
                  : null;
              setState(() {
                _customerAddress.text = addr.name;
                _customerArea.text = addr.area;
                _selectedArea = matchedArea;
                _syncDeliveryFee();
                _addingNewAddress = false;
              });
            },
          ),
        if (allAddresses.isNotEmpty) const SizedBox(height: 8),
        if (!_addingNewAddress && customer != null)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => setState(() {
                _addingNewAddress = true;
                _customerAddress.clear();
              }),
              icon: const Icon(Icons.add_location_alt_outlined, size: 18),
              label: const Text(
                'إضافة عنوان جديد',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ),
        // New customers pick an area too, so the delivery fee can auto-fill.
        if (!_addingNewAddress && customer == null && _areas.isNotEmpty) ...[
          _buildAreaDropdown(),
          const SizedBox(height: 8),
        ],
        if (_addingNewAddress) ...[
          _buildAreaDropdown(),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _customerAddress,
                  minLines: 1,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'العنوان الجديد',
                    prefixIcon: Icon(Icons.edit_outlined),
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'حفظ العنوان',
                onPressed:
                    _customerAddress.text.trim().isEmpty ||
                        customer == null ||
                        areaName.isEmpty
                    ? null
                    : () async {
                        final updatedAddresses = List<CustomerAddress>.from(
                          customer.addresses,
                        );
                        updatedAddresses.add(
                          CustomerAddress(
                            name: _customerAddress.text.trim(),
                            area: areaName,
                          ),
                        );
                        final updated = Customer(
                          phone: customer.phone,
                          name: customer.name,
                          addresses: updatedAddresses,
                        );
                        setState(() {
                          final idx = _customers.indexWhere(
                            (c) => _normalizePhone(c.phone) == phone,
                          );
                          if (idx != -1) _customers[idx] = updated;
                          _addingNewAddress = false;
                        });
                        await _saveCustomer(updated);
                        if (mounted)
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('تم حفظ العنوان بنجاح'),
                            ),
                          );
                      },
                icon: const Icon(Icons.check_circle, color: Colors.green),
              ),
              IconButton(
                tooltip: 'إلغاء',
                onPressed: () => setState(() {
                  _addingNewAddress = false;
                  _customerAddress.clear();
                }),
                icon: const Icon(Icons.cancel, color: _danger),
              ),
            ],
          ),
        ],
        if (!_addingNewAddress && (customer == null || allAddresses.isEmpty))
          TextField(
            controller: _customerAddress,
            minLines: 1,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: 'العنوان',
              prefixIcon: Icon(Icons.edit_outlined),
              isDense: true,
              contentPadding: EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 12,
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _confirmOrder() async {
    if (_cart.isEmpty || _saving) return;
    if (_orderType == OrderType.takeaway &&
        _takeawayCustomerAbsent &&
        _customerPhone.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('عند تعليم "العميل غير متواجد" يجب إدخال رقم الهاتف'),
        ),
      );
      return;
    }
    if (_orderType == OrderType.takeaway &&
        _takeawayCustomerAbsent &&
        _customerName.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('عند تعليم "العميل غير متواجد" يجب إدخال اسم العميل'),
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final prefs = await AppDb.getInstance();
      final now = _appNow();
      final order = {
        'number': _orderNumber,
        'createdAt': now.toIso8601String(),
        'type': _orderType.label,
        'total': _total,
        'deliveryFee': _delivery,
        'serviceFee': _service,
        'deliveryArea': _selectedArea?.name ?? '',
        'cashier': _cashierName.text.trim(),
        'shiftStartedAt': _shiftStartedAt?.toIso8601String(),
        'note': _orderNote.text.trim(),
        'customerPhone': _customerPhone.text.trim(),
        'customerName': _customerName.text.trim(),
        'customerAddress': _customerAddress.text.trim(),
        'customerArea': _customerArea.text.trim(),
        'items': _cart
            .map(
              (line) => {
                'name': line.product.name,
                'price': line.effectivePrice,
                'quantity': line.quantity,
                'soldByWeight': line.product.soldByWeight,
                'addOns': line.addOns.map((item) => item.toJson()).toList(),
                'note': line.note,
                'size': line.selectedSize ?? '',
              },
            )
            .toList(),
      };
      await prefs.saveOrder(order);
      await prefs.setInt('next_order_number', _orderNumber + 1);
      if (_customerPhone.text.trim().isNotEmpty) {
        final addrText = _customerAddress.text.trim();
        final areaText = _customerArea.text.trim();
        final newAddr = addrText.isNotEmpty || areaText.isNotEmpty
            ? [CustomerAddress(name: addrText, area: areaText)]
            : <CustomerAddress>[];
        await _saveCustomer(
          Customer(
            phone: _customerPhone.text.trim(),
            name: _customerName.text.trim(),
            addresses: newAddr,
          ),
        );
      }
      if (!mounted) return;
      final savedNumber = _orderNumber;
      final savedLines = _cart
          .map(
            (line) => CartLine(
              line.product,
              quantity: line.quantity,
              addOns: List<AddOn>.of(line.addOns),
              note: line.note,
              selectedSize: line.selectedSize,
            ),
          )
          .toList();
      final savedType = _orderType;
      final savedTotal = _total;
      final savedCustomerPhone = _customerPhone.text.trim();
      final savedCustomerName = _customerName.text.trim();
      final savedCustomerAddress = _customerAddress.text.trim();
      final savedCustomerArea = _customerArea.text.trim();
      // The fees actually charged (cashier edits included), not the area default.
      final savedDeliveryFee = _delivery;
      final savedServiceFee = _service;
      final savedOrderNote = _orderNote.text.trim();
      setState(() {
        _orderNumber++;
        _cart.clear();
        _customerPhone.clear();
        _customerName.clear();
        _customerAddress.clear();
        _customerArea.clear();
        _takeawayCustomerAbsent = false;
        _selectedArea = null;
        _addingNewAddress = false;
        _serviceOverride = null;
        _deliveryOverride = null;
        _serviceFeeCtrl.clear();
        _deliveryFeeCtrl.clear();
        _saving = false;
      });
      await _printKitchenTickets(
        savedNumber,
        savedLines,
        savedType,
        customerPhone: savedCustomerPhone,
        customerName: savedCustomerName,
        customerAddress: savedCustomerAddress,
        orderNote: savedOrderNote,
      );
      await _showSuccess(
        savedNumber,
        savedLines,
        savedType,
        savedTotal,
        customerPhone: savedCustomerPhone,
        customerName: savedCustomerName,
        customerAddress: savedCustomerAddress,
        customerArea: savedCustomerArea,
        deliveryFee: savedDeliveryFee,
        serviceFee: savedServiceFee,
      );
      _orderNote.clear();
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('تعذر حفظ الطلب: $error')));
    }
  }

  Future<void> _printKitchenTickets(
    int number,
    List<CartLine> lines,
    OrderType type, {
    String customerPhone = '',
    String customerName = '',
    String customerAddress = '',
    String orderNote = '',
  }) async {
    if (_demoMode) return;
    final kitchenPrinters = _printerConfigs
        .where((config) => _kitchenMode(config) != 'none')
        .toList();
    if (kitchenPrinters.isEmpty) return;
    final regular = pw.Font.ttf(
      await rootBundle.load('assets/fonts/Cairo-Regular.ttf'),
    );
    final bold = pw.Font.ttf(
      await rootBundle.load('assets/fonts/Cairo-Bold.ttf'),
    );
    final prefs = await AppDb.getInstance();
    final logoBase64 = prefs.safeString('restaurant_logo_base64');
    final logo = logoBase64 == null
        ? null
        : pw.MemoryImage(base64Decode(logoBase64));
    final isDelivery = type == OrderType.delivery;
    for (final config in kitchenPrinters) {
      final mode = _kitchenMode(config);
      final assigned = (config['categories'] as List<dynamic>? ?? [])
          .cast<String>();
      final matching = mode == 'main'
          ? List<CartLine>.of(lines)
          : lines
                .where((line) => assigned.contains(line.product.category))
                .toList();
      if (matching.isEmpty) continue;
      final document = pw.Document();
      document.addPage(
        pw.Page(
          pageFormat: const PdfPageFormat(
            72.1 * PdfPageFormat.mm,
            double.infinity,
          ),
          margin: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 4),
          theme: pw.ThemeData.withFont(base: regular, bold: bold),
          build: (_) => pw.Directionality(
            textDirection: pw.TextDirection.rtl,
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                if (logo != null) ...[
                  pw.Center(
                    child: pw.Image(logo, height: 78, fit: pw.BoxFit.contain),
                  ),
                  pw.SizedBox(height: 3),
                ],
                pw.Center(
                  child: pw.Text(
                    'إيصال مطبخ',
                    style: pw.TextStyle(
                      fontSize: 13,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ),
                pw.SizedBox(height: 3),
                _rxSep(),
                pw.SizedBox(height: 3),
                pw.Center(
                  child: pw.Text(
                    type.label,
                    style: pw.TextStyle(
                      fontSize: 12,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ),
                pw.SizedBox(height: 3),
                _rxSep(),
                pw.SizedBox(height: 3),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    pw.Text(
                      '#$number',
                      style: pw.TextStyle(
                        fontSize: 14,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    pw.Text(
                      DateFormat(
                        'yyyy/MM/dd - hh:mm a',
                        'en',
                      ).format(_appNow()),
                      style: pw.TextStyle(
                        fontSize: 9,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                if (isDelivery) ...[
                  pw.SizedBox(height: 3),
                  _rxSep(),
                  pw.SizedBox(height: 3),
                  if (customerName.isNotEmpty) _rxRow(customerName, 'الاسم'),
                  if (customerPhone.isNotEmpty) _rxRow(customerPhone, 'الهاتف'),
                  if (customerAddress.isNotEmpty)
                    _rxRow(customerAddress, 'العنوان'),
                ],
                pw.Table(
                  border: pw.TableBorder(
                    top: const pw.BorderSide(width: 1.5),
                    bottom: const pw.BorderSide(width: 1.5),
                    left: pw.BorderSide.none,
                    right: pw.BorderSide.none,
                    horizontalInside: const pw.BorderSide(width: 0.5),
                    verticalInside: const pw.BorderSide(width: 0.5),
                  ),
                  columnWidths: const {
                    0: pw.FixedColumnWidth(28),
                    1: pw.FlexColumnWidth(),
                  },
                  children: [
                    pw.TableRow(
                      decoration: const pw.BoxDecoration(
                        border: pw.Border(bottom: pw.BorderSide(width: 1.5)),
                      ),
                      children: [
                        pw.Padding(
                          padding: const pw.EdgeInsets.symmetric(
                            vertical: 3,
                            horizontal: 1,
                          ),
                          child: pw.Text(
                            'كم',
                            maxLines: 1,
                            softWrap: false,
                            textAlign: pw.TextAlign.center,
                            style: pw.TextStyle(
                              fontSize: 9,
                              fontWeight: pw.FontWeight.bold,
                            ),
                          ),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.symmetric(
                            vertical: 3,
                            horizontal: 2,
                          ),
                          child: pw.Text(
                            'الصنف',
                            style: pw.TextStyle(
                              fontSize: 9,
                              fontWeight: pw.FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                    ...matching.map(
                      (line) => pw.TableRow(
                        children: [
                          pw.Padding(
                            padding: const pw.EdgeInsets.symmetric(
                              vertical: 3,
                              horizontal: 2,
                            ),
                            child: pw.Text(
                              line.quantityLabel,
                              textAlign: pw.TextAlign.center,
                              style: pw.TextStyle(
                                fontSize: 10,
                                fontWeight: pw.FontWeight.bold,
                              ),
                            ),
                          ),
                          pw.Padding(
                            padding: const pw.EdgeInsets.symmetric(
                              vertical: 3,
                              horizontal: 2,
                            ),
                            child: pw.Column(
                              crossAxisAlignment: pw.CrossAxisAlignment.start,
                              children: [
                                pw.Text(
                                  '${line.product.name}${line.sizeLabel}',
                                  style: pw.TextStyle(
                                    fontSize: 10,
                                    fontWeight: pw.FontWeight.bold,
                                  ),
                                ),
                                ...line.addOns.map(
                                  (item) => pw.Text(
                                    '+ ${item.name}',
                                    style: pw.TextStyle(
                                      fontSize: 9,
                                      fontWeight: pw.FontWeight.bold,
                                    ),
                                  ),
                                ),
                                if (line.note.isNotEmpty)
                                  pw.Text(
                                    '⚠ ${line.note}',
                                    style: pw.TextStyle(
                                      fontSize: 9,
                                      fontWeight: pw.FontWeight.bold,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (orderNote.isNotEmpty) ...[
                  pw.SizedBox(height: 3),
                  pw.Text(
                    'ملاحظات الطلب: $orderNote',
                    style: pw.TextStyle(
                      fontSize: 10,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ],
                pw.SizedBox(height: 3),
                pw.Center(
                  child: pw.Text(
                    'يرجى التحضير فوراً',
                    style: pw.TextStyle(
                      fontSize: 11,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ),
                pw.SizedBox(height: 4),
              ],
            ),
          ),
        ),
      );
      final bytes = await document.save();
      await Printing.directPrintPdf(
        printer: Printer(url: config['url'] as String),
        onLayout: (_) async => bytes,
        name: 'مطبخ-$number',
      );
    }
  }

  Future<void> _showSuccess(
    int number,
    List<CartLine> lines,
    OrderType type,
    double total, {
    String customerPhone = '',
    String customerName = '',
    String customerAddress = '',
    String customerArea = '',
    double deliveryFee = 0,
    double serviceFee = 0,
  }) async {
    try {
      await _printReceipt(
        number,
        lines,
        type,
        total,
        customerPhone: customerPhone,
        customerName: customerName,
        customerAddress: customerAddress,
        customerArea: customerArea,
        deliveryFee: deliveryFee,
        serviceFee: serviceFee,
      );
    } catch (_) {}
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'تم حفظ الطلب #$number — الإجمالي ${total.toStringAsFixed(2)} ج.م',
        ),
      ),
    );
  }

  static pw.Widget _rxSep() => pw.Container(
    height: 1.5,
    decoration: const pw.BoxDecoration(color: PdfColors.black),
  );

  static pw.Widget _rxRow(String label, String value) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            value,
            style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
          ),
          pw.Text(
            '$label:',
            style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
          ),
        ],
      ),
    );
  }

  static pw.Widget _rxTotal(
    String label,
    String amount, {
    double fontSize = 10,
  }) {
    final style = pw.TextStyle(
      fontWeight: pw.FontWeight.bold,
      fontSize: fontSize,
    );
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Text('$label: $amount', style: style),
    );
  }

  static pw.Widget _rxProductsTable(List<CartLine> lines) {
    pw.TextStyle hdr() =>
        pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold);
    pw.TextStyle cell() =>
        pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold);
    pw.TextStyle sub() =>
        pw.TextStyle(fontSize: 7, fontWeight: pw.FontWeight.bold);

    return pw.Table(
      border: pw.TableBorder(
        top: const pw.BorderSide(width: 1.5),
        bottom: const pw.BorderSide(width: 1.5),
        left: pw.BorderSide.none,
        right: pw.BorderSide.none,
        horizontalInside: const pw.BorderSide(width: 0.5),
        verticalInside: const pw.BorderSide(width: 0.5),
      ),
      columnWidths: const {
        0: pw.FixedColumnWidth(38),
        1: pw.FixedColumnWidth(24),
        2: pw.FixedColumnWidth(16),
        3: pw.FlexColumnWidth(),
      },
      children: [
        pw.TableRow(
          decoration: const pw.BoxDecoration(
            border: pw.Border(bottom: pw.BorderSide(width: 1.5)),
          ),
          children: [
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(
                vertical: 3,
                horizontal: 2,
              ),
              child: pw.Text(
                'الإجمالي',
                textAlign: pw.TextAlign.center,
                style: hdr(),
              ),
            ),
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(
                vertical: 3,
                horizontal: 2,
              ),
              child: pw.Text(
                'سعر',
                textAlign: pw.TextAlign.center,
                style: hdr(),
              ),
            ),
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(
                vertical: 3,
                horizontal: 1,
              ),
              child: pw.Text(
                'كم',
                maxLines: 1,
                softWrap: false,
                textAlign: pw.TextAlign.center,
                style: hdr(),
              ),
            ),
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(
                vertical: 3,
                horizontal: 2,
              ),
              child: pw.Text('المنتج', style: hdr()),
            ),
          ],
        ),
        ...lines.map(
          (line) => pw.TableRow(
            children: [
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(
                  vertical: 3,
                  horizontal: 2,
                ),
                child: pw.Text(
                  _fmtPrice(line.total),
                  textAlign: pw.TextAlign.center,
                  style: cell(),
                ),
              ),
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(
                  vertical: 3,
                  horizontal: 2,
                ),
                child: pw.Text(
                  _fmtPrice(line.effectivePrice),
                  textAlign: pw.TextAlign.center,
                  style: cell(),
                ),
              ),
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(
                  vertical: 3,
                  horizontal: 2,
                ),
                child: pw.Text(
                  line.quantityLabel,
                  textAlign: pw.TextAlign.center,
                  style: cell(),
                ),
              ),
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(
                  vertical: 3,
                  horizontal: 2,
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      '${line.product.name}${line.sizeLabel}',
                      style: cell(),
                    ),
                    ...line.addOns.map(
                      (ex) => pw.Text(
                        '+ ${ex.name}  ${_fmtPrice(ex.price)}',
                        style: sub(),
                      ),
                    ),
                    if (line.note.isNotEmpty)
                      pw.Text('* ${line.note}', style: sub()),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  static String _invoiceTitle(OrderType type) => switch (type) {
    OrderType.delivery => 'إيصال توصيل',
    OrderType.dineIn => 'فاتورة صالة',
    OrderType.takeaway => 'فاتورة استلام',
  };

  Future<void> _printReceipt(
    int number,
    List<CartLine> lines,
    OrderType type,
    double total, {
    String customerPhone = '',
    String customerName = '',
    String customerAddress = '',
    String customerArea = '',
    double deliveryFee = 0,
    double serviceFee = 0,
  }) async {
    if (_demoMode) return;
    final prefs = await AppDb.getInstance();
    final restaurantName = prefs.safeString('restaurant_name') ?? 'RestoPOS';
    final phoneNumbers = _savedPhoneNumbers(prefs);
    final logoBase64 = prefs.safeString('restaurant_logo_base64');
    final logo = logoBase64 == null
        ? null
        : pw.MemoryImage(base64Decode(logoBase64));
    final regular = pw.Font.ttf(
      await rootBundle.load('assets/fonts/Cairo-Regular.ttf'),
    );
    final bold = pw.Font.ttf(
      await rootBundle.load('assets/fonts/Cairo-Bold.ttf'),
    );
    final isDelivery = type == OrderType.delivery;
    final subtotal = lines.fold(0.0, (sum, line) => sum + line.total);
    final document = pw.Document();
    document.addPage(
      pw.Page(
        pageFormat: const PdfPageFormat(
          72.1 * PdfPageFormat.mm,
          double.infinity,
          marginAll: 2 * PdfPageFormat.mm,
        ),
        theme: pw.ThemeData.withFont(base: regular, bold: bold),
        build: (_) => pw.Directionality(
          textDirection: pw.TextDirection.rtl,
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: [
              if (logo != null) ...[
                pw.Center(
                  child: pw.Image(logo, height: 78, fit: pw.BoxFit.contain),
                ),
                pw.SizedBox(height: 3),
              ],
              if (restaurantName.isNotEmpty) ...[
                pw.Center(
                  child: pw.Text(
                    restaurantName,
                    style: pw.TextStyle(
                      fontSize: 14,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ),
                pw.SizedBox(height: 2),
              ],
              if (phoneNumbers.isNotEmpty) ...[
                pw.Center(
                  child: pw.Text(
                    phoneNumbers
                        .map(
                          (n) => n.length > 11
                              ? n.substring(0, 11)
                              : n.padRight(11),
                        )
                        .join(' | '),
                    style: pw.TextStyle(
                      fontSize: 10,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ),
                pw.SizedBox(height: 3),
              ] else
                pw.SizedBox(height: 3),
              _rxSep(),
              pw.SizedBox(height: 3),
              pw.Center(
                child: pw.Text(
                  _invoiceTitle(type),
                  style: pw.TextStyle(
                    fontSize: 12,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
              ),
              pw.SizedBox(height: 3),
              _rxSep(),
              pw.SizedBox(height: 3),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    '#$number',
                    style: pw.TextStyle(
                      fontSize: 11,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.Text(
                    DateFormat('yyyy/MM/dd - hh:mm a', 'en').format(_appNow()),
                    style: pw.TextStyle(
                      fontSize: 9,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ],
              ),
              pw.SizedBox(height: 4),
              _rxSep(),
              pw.SizedBox(height: 4),
              if (customerName.isNotEmpty) _rxRow(customerName, 'الاسم'),
              if (customerPhone.isNotEmpty) _rxRow(customerPhone, 'الهاتف'),
              if (isDelivery) ...[
                if (customerAddress.isNotEmpty)
                  _rxRow(customerAddress, 'العنوان'),
                if (customerArea.isNotEmpty) _rxRow(customerArea, 'المنطقة'),
              ],
              pw.SizedBox(height: 4),
              _rxSep(),
              pw.SizedBox(height: 4),
              _rxProductsTable(lines),
              pw.SizedBox(height: 4),
              _rxTotal('مجموع المنتجات', '${_fmtPrice(subtotal)} ج.م'),
              if (isDelivery && deliveryFee > 0)
                _rxTotal('سعر التوصيل', '${_fmtPrice(deliveryFee)} ج.م'),
              if (type == OrderType.dineIn && serviceFee > 0)
                _rxTotal('الخدمة', '${_fmtPrice(serviceFee)} ج.م'),
              pw.SizedBox(height: 2),
              _rxTotal(
                'الإجمالي النهائي',
                '${_fmtPrice(total)} ج.م',
                fontSize: 12,
              ),
              pw.SizedBox(height: 4),
              _rxSep(),
              pw.SizedBox(height: 6),
              pw.Center(
                child: pw.Text(
                  'شكراً لزيارتكم',
                  style: pw.TextStyle(
                    fontWeight: pw.FontWeight.bold,
                    fontSize: 10,
                  ),
                ),
              ),
              pw.SizedBox(height: 4),
            ],
          ),
        ),
      ),
    );
    final bytes = await document.save();
    final invoicePrinters = _printerConfigs.where(_printsInvoices).toList();
    if (invoicePrinters.isNotEmpty) {
      for (final config in invoicePrinters) {
        await Printing.directPrintPdf(
          printer: Printer(url: config['url'] as String),
          onLayout: (_) async => bytes,
          name: 'فاتورة-$number',
        );
      }
    }
  }

  Future<bool?> _editOrder(
    BuildContext outerContext,
    Map<String, dynamic> order,
  ) async {
    final nameCtrl = TextEditingController(
      text: order['customerName'] as String? ?? '',
    );
    final phoneCtrl = TextEditingController(
      text: order['customerPhone'] as String? ?? '',
    );
    final addressCtrl = TextEditingController(
      text: order['customerAddress'] as String? ?? '',
    );
    final areaCtrl = TextEditingController(
      text: order['customerArea'] as String? ?? '',
    );
    final noteCtrl = TextEditingController(
      text: order['note'] as String? ?? '',
    );
    final deliveryFeeCtrl = TextEditingController(
      text: ((order['deliveryFee'] as num?)?.toDouble() ?? 0).toStringAsFixed(
        2,
      ),
    );
    String type = order['type'] as String;
    List<dynamic> items = List<Map<String, dynamic>>.from(
      (order['items'] as List<dynamic>?)?.map(
            (e) => Map<String, dynamic>.from(e as Map),
          ) ??
          [],
    );
    final result = await showDialog<bool>(
      context: outerContext,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          backgroundColor: _surfaceHigh,
          title: Text(
            'تعديل الطلب #${order['number']}',
            style: const TextStyle(fontSize: 18),
          ),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: type,
                          decoration: const InputDecoration(
                            labelText: 'نوع الطلب',
                            isDense: true,
                          ),
                          items: ['صالة', 'توصيل', 'استلام']
                              .map(
                                (t) =>
                                    DropdownMenuItem(value: t, child: Text(t)),
                              )
                              .toList(),
                          onChanged: (v) => refresh(() => type = v ?? type),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'اسم العميل',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: phoneCtrl,
                    decoration: const InputDecoration(
                      labelText: 'رقم الهاتف',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: addressCtrl,
                    decoration: const InputDecoration(
                      labelText: 'العنوان',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: areaCtrl,
                    decoration: const InputDecoration(
                      labelText: 'المنطقة',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: deliveryFeeCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'رسوم التوصيل',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(
                      labelText: 'ملاحظة',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Divider(),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Text(
                        'العناصر',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(
                          Icons.add_circle_outline,
                          color: _primary,
                        ),
                        tooltip: 'إضافة صنف',
                        onPressed: () async {
                          final selected =
                              await showDialog<Map<String, dynamic>>(
                                context: context,
                                builder: (ctx) =>
                                    _ProductPickerDialog(products: _products),
                              );
                          if (selected != null) {
                            refresh(() => items.add(selected));
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ...items.asMap().entries.map((entry) {
                    final i = entry.key;
                    final item = entry.value;
                    final qty = (item['quantity'] as num?)?.toInt() ?? 1;
                    final price = (item['price'] as num?)?.toDouble() ?? 0;
                    final name = item['name'] as String? ?? '';
                    return Card(
                      margin: const EdgeInsets.only(bottom: 4),
                      child: ListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                        ),
                        title: Text(name, style: const TextStyle(fontSize: 13)),
                        subtitle: Text(
                          '${_fmtPrice(price)} ج.م × $qty',
                          style: const TextStyle(fontSize: 12),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(
                                Icons.remove_circle_outline,
                                size: 18,
                              ),
                              onPressed: () => refresh(() {
                                if (qty > 1) {
                                  items[i] = Map<String, dynamic>.from(item)
                                    ..['quantity'] = qty - 1;
                                } else {
                                  items.removeAt(i);
                                }
                              }),
                            ),
                            Text(
                              '$qty',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.add_circle_outline,
                                size: 18,
                              ),
                              onPressed: () => refresh(() {
                                items[i] = Map<String, dynamic>.from(item)
                                  ..['quantity'] = qty + 1;
                              }),
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.delete_outline,
                                size: 18,
                                color: _danger,
                              ),
                              onPressed: () => refresh(() => items.removeAt(i)),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء'),
            ),
            FilledButton.icon(
              onPressed: () {
                final deliveryFee =
                    double.tryParse(deliveryFeeCtrl.text.trim()) ?? 0;
                final subtotal = items.fold<double>(
                  0,
                  (sum, i) =>
                      sum +
                      ((i['price'] as num?)?.toDouble() ?? 0) *
                          ((i['quantity'] as num?)?.toDouble() ?? 1),
                );
                order['type'] = type;
                order['customerName'] = nameCtrl.text.trim();
                order['customerPhone'] = phoneCtrl.text.trim();
                order['customerAddress'] = addressCtrl.text.trim();
                order['customerArea'] = areaCtrl.text.trim();
                order['note'] = noteCtrl.text.trim();
                order['deliveryFee'] = deliveryFee;
                order['items'] = items;
                // Keep the saved dine-in service charge; other types have none.
                final serviceFee = type == OrderType.dineIn.label
                    ? ((order['serviceFee'] as num?)?.toDouble() ?? 0)
                    : 0.0;
                order['serviceFee'] = serviceFee;
                order['total'] = subtotal + serviceFee + deliveryFee;
                Navigator.pop(context, true);
              },
              icon: const Icon(Icons.save),
              label: const Text('حفظ التعديلات'),
            ),
          ],
        ),
      ),
    );
    if (result == true) {
      final prefs = await AppDb.getInstance();
      await prefs.saveOrder(order);
    }
    nameCtrl.dispose();
    phoneCtrl.dispose();
    addressCtrl.dispose();
    areaCtrl.dispose();
    noteCtrl.dispose();
    deliveryFeeCtrl.dispose();
    return result;
  }

  Future<void> _showShiftOrders() async {
    final startedAt = _shiftStartedAt;
    if (startedAt == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('لا يوجد شيفت مفتوح حالياً')),
      );
      return;
    }
    final prefs = await AppDb.getInstance();
    final allOrders = await prefs.getOrders();
    final shiftOrders = allOrders
        .where((o) => o['shiftStartedAt'] == startedAt.toIso8601String())
        .toList();
    final sales = shiftOrders.fold<double>(
      0,
      (sum, o) => sum + (o['total'] as num).toDouble(),
    );
    final deliveryFees = shiftOrders.fold<double>(
      0,
      (sum, o) => sum + ((o['deliveryFee'] as num?)?.toDouble() ?? 0),
    );
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: _surfaceLow,
        child: SizedBox(
          width: 900,
          height: 650,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.all(20),
                child: Row(
                  children: [
                    const Icon(Icons.receipt_long, color: _primary),
                    const SizedBox(width: 10),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'طلبات الوردية',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          '${_cashierName.text.trim()} • ${DateFormat('yyyy/MM/dd', 'en').format(startedAt)} • ${shiftOrders.length} طلب • ${sales.toStringAsFixed(2)} ج.م',
                          style: const TextStyle(fontSize: 12, color: _muted),
                        ),
                      ],
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              if (shiftOrders.isEmpty)
                const Expanded(
                  child: Center(
                    child: Text(
                      'لم يتم تسجيل طلبات في هذا الشيفت',
                      style: TextStyle(color: _muted),
                    ),
                  ),
                )
              else
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.vertical,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        headingRowColor: WidgetStateProperty.all(_surfaceHigh),
                        dataRowColor: WidgetStateProperty.resolveWith(
                          (states) => states.contains(WidgetState.selected)
                              ? _primary.withValues(alpha: .08)
                              : null,
                        ),
                        columns: const [
                          DataColumn(
                            label: Text(
                              '#',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          DataColumn(
                            label: Text(
                              'الوقت',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          DataColumn(
                            label: Text(
                              'النوع',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          DataColumn(
                            label: Text(
                              'العميل',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          DataColumn(
                            label: Text(
                              'العنوان',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          DataColumn(
                            label: Text(
                              'العناصر',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          DataColumn(
                            label: Text(
                              'التوصيل',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            numeric: true,
                          ),
                          DataColumn(
                            label: Text(
                              'الإجمالي',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            numeric: true,
                          ),
                          DataColumn(
                            label: Text(
                              'إجراءات',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                        rows: shiftOrders.map((order) {
                          final date = DateTime.parse(
                            order['createdAt'] as String,
                          );
                          final items =
                              (order['items'] as List<dynamic>?) ?? [];
                          final itemSummary = items
                              .map((i) => '${i['name']}×${i['quantity']}')
                              .join(', ');
                          final type = order['type'] as String;
                          final typeColor = type == 'توصيل'
                              ? Colors.orange
                              : type == 'صالة'
                              ? Colors.blue
                              : Colors.teal;
                          return DataRow(
                            cells: [
                              DataCell(
                                Text(
                                  '#${order['number']}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              DataCell(
                                Text(
                                  DateFormat('hh:mm a', 'en').format(date),
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              DataCell(
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: typeColor.withValues(alpha: .12),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    type,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: typeColor,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ),
                              DataCell(
                                Text(
                                  order['customerName'] as String? ?? '',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              DataCell(
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 150,
                                  ),
                                  child: Text(
                                    '${order['customerAddress'] as String? ?? ''}${(order['customerArea'] as String? ?? '').isNotEmpty ? ' (${order['customerArea']})' : ''}',
                                    style: const TextStyle(fontSize: 12),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              DataCell(
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 220,
                                  ),
                                  child: Text(
                                    itemSummary,
                                    style: const TextStyle(fontSize: 12),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              DataCell(
                                Text(
                                  ((order['deliveryFee'] as num?)?.toDouble() ??
                                              0) >
                                          0
                                      ? '${(order['deliveryFee'] as num).toStringAsFixed(2)} ج.م'
                                      : '—',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color:
                                        ((order['deliveryFee'] as num?)
                                                    ?.toDouble() ??
                                                0) >
                                            0
                                        ? Colors.orange
                                        : _muted,
                                  ),
                                ),
                              ),
                              DataCell(
                                Text(
                                  '${(order['total'] as num).toStringAsFixed(2)} ج.م',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: _primary,
                                  ),
                                ),
                              ),
                              DataCell(
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: const Icon(
                                        Icons.edit_outlined,
                                        size: 18,
                                        color: _primary,
                                      ),
                                      tooltip: 'تعديل الطلب',
                                      onPressed: () async {
                                        final updated = await _editOrder(
                                          context,
                                          order,
                                        );
                                        if (updated == true &&
                                            context.mounted) {
                                          Navigator.pop(context);
                                          _showShiftOrders();
                                        }
                                      },
                                    ),
                                    IconButton(
                                      icon: const Icon(
                                        Icons.delete_outline,
                                        size: 18,
                                        color: _danger,
                                      ),
                                      tooltip: 'إلغاء الطلب',
                                      onPressed: () async {
                                        final confirm = await showDialog<bool>(
                                          context: context,
                                          builder: (ctx) => AlertDialog(
                                            title: const Text('إلغاء الطلب'),
                                            content: Text(
                                              'هل تريد إلغاء الطلب #${order['number']}؟',
                                            ),
                                            actions: [
                                              TextButton(
                                                onPressed: () =>
                                                    Navigator.pop(ctx, false),
                                                child: const Text('لا'),
                                              ),
                                              FilledButton(
                                                style: FilledButton.styleFrom(
                                                  backgroundColor: _danger,
                                                ),
                                                onPressed: () =>
                                                    Navigator.pop(ctx, true),
                                                child: const Text('نعم، إلغاء'),
                                              ),
                                            ],
                                          ),
                                        );
                                        if (confirm == true) {
                                          final prefs =
                                              await AppDb.getInstance();
                                          await prefs.deleteOrder(
                                            (order['number'] as num).toInt(),
                                            order['createdAt'] as String,
                                          );
                                          if (context.mounted) {
                                            Navigator.pop(context);
                                            _showShiftOrders();
                                          }
                                        }
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          );
                        }).toList(),
                      ),
                    ),
                  ),
                ),
              if (shiftOrders.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  decoration: const BoxDecoration(
                    color: _surfaceHigh,
                    border: Border(top: BorderSide(color: _outline)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        'إجمالي الطلبات: ${shiftOrders.length}   ',
                        style: const TextStyle(fontSize: 13),
                      ),
                      if (deliveryFees > 0)
                        Text(
                          'رسوم التوصيل: ${deliveryFees.toStringAsFixed(2)} ج.م   ',
                          style: const TextStyle(
                            fontSize: 13,
                            color: Colors.orange,
                          ),
                        ),
                      Text(
                        'إجمالي المبيعات: ${sales.toStringAsFixed(2)} ج.م',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: _primary,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _setupPrinter() async {
    final printers = await Printing.listPrinters();
    if (!mounted) return;
    if (printers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'لا توجد طابعات مثبّتة في Windows. ثبّت تعريف الطابعة أولًا.',
          ),
        ),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: const Text('إعدادات طابعات المطعم'),
          content: SizedBox(
            width: 650,
            height: 430,
            child: Column(
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'يمكن إضافة أكثر من طابعة وتحديد دور كل واحدة.',
                        style: TextStyle(color: _muted),
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: () async {
                        final config = await _showAddPrinterDialog(printers);
                        if (config == null) return;
                        final existingIndex = _printerConfigs.indexWhere(
                          (item) => item['url'] == config['url'],
                        );
                        if (existingIndex == -1) {
                          _printerConfigs.add(config);
                        } else {
                          _printerConfigs[existingIndex] = config;
                          if (mounted) {
                            ScaffoldMessenger.of(this.context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'تم تحديث توجيه الطابعة الموجودة بدلًا من تكرارها',
                                ),
                              ),
                            );
                          }
                        }
                        await _savePrinterConfigs();
                        refresh(() {});
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('إضافة طابعة'),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Expanded(
                  child: _printerConfigs.isEmpty
                      ? const Center(child: Text('لم تتم إضافة طابعات بعد'))
                      : ListView.separated(
                          itemCount: _printerConfigs.length,
                          separatorBuilder: (_, _) => const Divider(),
                          itemBuilder: (_, index) {
                            final config = _printerConfigs[index];
                            final printsInvoice = _printsInvoices(config);
                            final kitchenMode = _kitchenMode(config);
                            final selectedCategories =
                                (config['categories'] as List<dynamic>? ?? [])
                                    .cast<String>();
                            final roles = <String>[
                              if (printsInvoice) 'فاتورة العميل وتقارير الشيفت',
                              if (kitchenMode == 'main')
                                'المطبخ الرئيسي — الطلب كامل',
                              if (kitchenMode == 'categories')
                                'أقسام: ${selectedCategories.join('، ')}',
                            ];
                            return ListTile(
                              leading: Icon(
                                kitchenMode != 'none'
                                    ? Icons.account_tree_outlined
                                    : Icons.receipt_long_outlined,
                                color: _primary,
                              ),
                              title: Text(config['name'] as String),
                              subtitle: Text(roles.join('\n')),
                              isThreeLine: roles.length > 1,
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    tooltip: 'تعديل التوجيه',
                                    onPressed: () async {
                                      final updated =
                                          await _showAddPrinterDialog(
                                            printers,
                                            initial: config,
                                          );
                                      if (updated == null) return;
                                      _printerConfigs[index] = updated;
                                      await _savePrinterConfigs();
                                      refresh(() {});
                                    },
                                    icon: const Icon(
                                      Icons.edit_outlined,
                                      color: _primary,
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'حذف الطابعة',
                                    onPressed: () async {
                                      _printerConfigs.removeAt(index);
                                      await _savePrinterConfigs();
                                      refresh(() {});
                                    },
                                    icon: const Icon(
                                      Icons.delete_outline,
                                      color: _danger,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('تم'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _savePrinterConfigs() async {
    final prefs = await AppDb.getInstance();
    await prefs.setStringList(
      'printer_configs',
      _printerConfigs.map(jsonEncode).toList(),
    );
    if (mounted) setState(() {});
  }

  Future<Map<String, dynamic>?> _showAddPrinterDialog(
    List<Printer> printers, {
    Map<String, dynamic>? initial,
  }) async {
    var selectedUrl = initial?['url'] as String? ?? printers.first.url;
    var printInvoice = initial == null ? true : _printsInvoices(initial);
    var kitchenMode = initial == null ? 'none' : _kitchenMode(initial);
    final selectedCategories = (initial?['categories'] as List<dynamic>? ?? [])
        .cast<String>()
        .toSet();
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: Text(
            initial == null
                ? 'إضافة طابعة وتحديد مسارها'
                : 'تعديل توجيه الطابعة',
          ),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: selectedUrl,
                  decoration: const InputDecoration(labelText: 'طابعة Windows'),
                  items: printers
                      .map(
                        (printer) => DropdownMenuItem(
                          value: printer.url,
                          child: Text(printer.name),
                        ),
                      )
                      .toList(),
                  onChanged: (value) => refresh(() => selectedUrl = value!),
                ),
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: printInvoice,
                  title: const Text('طباعة فاتورة العميل'),
                  subtitle: const Text(
                    'تستخدم أيضًا لطباعة تقرير إغلاق الشيفت',
                  ),
                  secondary: const Icon(
                    Icons.receipt_long_outlined,
                    color: _primary,
                  ),
                  onChanged: (value) => refresh(() => printInvoice = value),
                ),
                const Divider(),
                const Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    'توجيه المطبخ',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: 'none',
                      icon: Icon(Icons.block),
                      label: Text('بدون'),
                    ),
                    ButtonSegment(
                      value: 'main',
                      icon: Icon(Icons.soup_kitchen_outlined),
                      label: Text('رئيسية — كامل'),
                    ),
                    ButtonSegment(
                      value: 'categories',
                      icon: Icon(Icons.call_split),
                      label: Text('فرعية — أقسام'),
                    ),
                  ],
                  selected: {kitchenMode},
                  onSelectionChanged: (value) =>
                      refresh(() => kitchenMode = value.first),
                ),
                if (kitchenMode == 'categories') ...[
                  const SizedBox(height: 14),
                  const Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      'اختر الكاتيجوري التي تذهب لهذه الطابعة',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  const SizedBox(height: 6),
                  SizedBox(
                    height: 180,
                    child: ListView(
                      children: categories
                          .where((value) => value != 'الكل')
                          .map(
                            (category) => CheckboxListTile(
                              dense: true,
                              value: selectedCategories.contains(category),
                              title: Text(category),
                              onChanged: (checked) => refresh(
                                () => checked == true
                                    ? selectedCategories.add(category)
                                    : selectedCategories.remove(category),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                if (!printInvoice && kitchenMode == 'none') {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'اختر فاتورة العميل أو أحد مسارات المطبخ على الأقل',
                      ),
                    ),
                  );
                  return;
                }
                if (kitchenMode == 'categories' && selectedCategories.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'اختر كاتيجوري واحدة على الأقل للطابعة الفرعية',
                      ),
                    ),
                  );
                  return;
                }
                final printer = printers.firstWhere(
                  (value) => value.url == selectedUrl,
                );
                Navigator.pop(context, {
                  'url': printer.url,
                  'name': printer.name,
                  'printInvoice': printInvoice,
                  'kitchenMode': kitchenMode,
                  'categories': selectedCategories.toList(),
                });
              },
              child: Text(initial == null ? 'إضافة' : 'حفظ التوجيه'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _closeShift() async {
    final startedAt = _shiftStartedAt;
    if (startedAt == null) return;
    final prefs = await AppDb.getInstance();
    final allOrders = await prefs.getOrdersForShift(
      startedAt.toIso8601String(),
    );
    final sales = allOrders.fold<double>(
      0,
      (sum, order) => sum + (order['total'] as num).toDouble(),
    );
    if (!mounted) return;
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('إغلاق الشيفت'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('الكاشير: ${_cashierName.text.trim()}'),
                Text('مدة الشيفت: $_shiftDuration'),
                Text('عدد الطلبات: ${allOrders.length}'),
                Text('مبيعات الشيفت: ${sales.toStringAsFixed(2)} ج.م'),
                Text(
                  'الرصيد المتوقع: ${(_shiftOpeningBalance + sales).toStringAsFixed(2)} ج.م',
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('تأكيد إغلاق الشيفت'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed) return;
    final shifts = prefs.safeStringList('cashier_shifts') ?? [];
    shifts.insert(
      0,
      jsonEncode({
        'cashier': _cashierName.text.trim(),
        'startedAt': startedAt.toIso8601String(),
        'closedAt': _appNow().toIso8601String(),
        'openingBalance': _shiftOpeningBalance,
        'sales': sales,
        'ordersCount': allOrders.length,
      }),
    );
    await prefs.setStringList('cashier_shifts', shifts.take(500).toList());
    await prefs.remove('active_cashier_shift');
    _shiftTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _shiftStartedAt = null;
      _shiftOpeningBalance = 0;
      _cart.clear();
      _openingBalance.clear();
    });
    final shouldPrint = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('طباعة التقرير'),
        content: const Text('هل تريد طباعة تقرير الشيفت؟'),
        actionsAlignment: MainAxisAlignment.spaceBetween,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('تخطي'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.print),
            label: const Text('طباعة'),
          ),
        ],
      ),
    );
    if (shouldPrint == true) {
      try {
        await _printShiftReport(startedAt, allOrders, sales);
      } catch (error) {
        if (mounted)
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('تعذرت طباعة تقرير الشيفت: $error')),
          );
      }
    }
  }

  Future<void> _printShiftReport(
    DateTime startedAt,
    List<Map<String, dynamic>> orders,
    double sales,
  ) async {
    if (_demoMode) return;
    final printers = _printerConfigs.where(_printsInvoices).toList();
    if (printers.isEmpty) return;
    final regular = pw.Font.ttf(
      await rootBundle.load('assets/fonts/Cairo-Regular.ttf'),
    );
    final bold = pw.Font.ttf(
      await rootBundle.load('assets/fonts/Cairo-Bold.ttf'),
    );
    final prefs = await AppDb.getInstance();
    final restaurantName = prefs.safeString('restaurant_name') ?? 'RestoPOS';
    final address = prefs.safeString('restaurant_address') ?? '';
    final phoneNumbers = _savedPhoneNumbers(prefs);
    final commercial = prefs.safeString('commercial_register') ?? '';
    final tax = prefs.safeString('tax_number') ?? '';
    final logoBase64 = prefs.safeString('restaurant_logo_base64');
    final logo = logoBase64 == null
        ? null
        : pw.MemoryImage(base64Decode(logoBase64));
    final typeCounts = <String, int>{};
    final productCounts = <String, double>{};
    final weightedProducts = <String>{};
    for (final order in orders) {
      final type = order['type'] as String;
      typeCounts[type] = (typeCounts[type] ?? 0) + 1;
      for (final raw in order['items'] as List<dynamic>) {
        final item = raw as Map<String, dynamic>;
        final name = item['name'] as String;
        productCounts[name] =
            (productCounts[name] ?? 0) + (item['quantity'] as num).toDouble();
        if (item['soldByWeight'] == true) weightedProducts.add(name);
      }
    }
    final document = pw.Document();
    document.addPage(
      pw.Page(
        pageFormat: const PdfPageFormat(
          72.1 * PdfPageFormat.mm,
          double.infinity,
          marginAll: 4 * PdfPageFormat.mm,
        ),
        theme: pw.ThemeData.withFont(base: regular, bold: bold),
        build: (_) => pw.Directionality(
          textDirection: pw.TextDirection.rtl,
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: [
              if (logo != null)
                pw.Center(
                  child: pw.Image(
                    logo,
                    width: 54,
                    height: 54,
                    fit: pw.BoxFit.contain,
                  ),
                ),
              pw.Text(
                restaurantName,
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(font: bold, fontSize: 15),
              ),
              if (address.isNotEmpty)
                pw.Text(
                  address,
                  textAlign: pw.TextAlign.center,
                  style: const pw.TextStyle(fontSize: 8),
                ),
              if (phoneNumbers.isNotEmpty)
                pw.FittedBox(
                  fit: pw.BoxFit.scaleDown,
                  child: pw.Text(
                    'هاتف: ${phoneNumbers.join('  •  ')}',
                    style: const pw.TextStyle(fontSize: 7),
                  ),
                ),
              if (commercial.isNotEmpty)
                pw.Text(
                  'سجل تجاري: $commercial',
                  textAlign: pw.TextAlign.center,
                  style: const pw.TextStyle(fontSize: 8),
                ),
              if (tax.isNotEmpty)
                pw.Text(
                  'رقم ضريبي: $tax',
                  textAlign: pw.TextAlign.center,
                  style: const pw.TextStyle(fontSize: 8),
                ),
              pw.Text(
                'تقرير إغلاق الشيفت',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(font: bold, fontSize: 17),
              ),
              pw.Text(
                _cashierName.text.trim(),
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(font: bold),
              ),
              pw.Divider(thickness: 1.5),
              _shiftPdfRow(
                'البداية',
                DateFormat('yyyy/MM/dd - hh:mm a', 'en').format(startedAt),
                bold,
              ),
              _shiftPdfRow(
                'النهاية',
                DateFormat('yyyy/MM/dd - hh:mm a', 'en').format(_appNow()),
                bold,
              ),
              _shiftPdfRow('مدة الشيفت', _shiftDuration, bold),
              _shiftPdfRow(
                'رصيد البداية',
                '${_shiftOpeningBalance.toStringAsFixed(2)} ج.م',
                bold,
              ),
              pw.Divider(),
              _shiftPdfRow('عدد الطلبات', '${orders.length}', bold),
              ...typeCounts.entries.map(
                (entry) => _shiftPdfRow(entry.key, '${entry.value}', bold),
              ),
              pw.Divider(),
              _shiftPdfRow(
                'إجمالي المبيعات',
                '${sales.toStringAsFixed(2)} ج.م',
                bold,
              ),
              _shiftPdfRow(
                'الرصيد المتوقع',
                '${(_shiftOpeningBalance + sales).toStringAsFixed(2)} ج.م',
                bold,
                strong: true,
              ),
              pw.Divider(thickness: 1.5),
              pw.Text(
                'المنتجات المباعة',
                style: pw.TextStyle(font: bold, fontSize: 12),
              ),
              ...productCounts.entries.map(
                (entry) => _shiftPdfRow(
                  entry.key,
                  weightedProducts.contains(entry.key)
                      ? '${entry.value.toStringAsFixed(3)} كجم'
                      : entry.value.toStringAsFixed(0),
                  bold,
                ),
              ),
              pw.Divider(thickness: 1.5),
              pw.Text('--- نهاية التقرير ---', textAlign: pw.TextAlign.center),
            ],
          ),
        ),
      ),
    );
    final bytes = await document.save();
    for (final config in printers) {
      await Printing.directPrintPdf(
        printer: Printer(url: config['url'] as String),
        onLayout: (_) async => bytes,
        name: 'تقرير-الشيفت',
      );
    }
  }

  pw.Widget _shiftPdfRow(
    String label,
    String value,
    pw.Font bold, {
    bool strong = false,
  }) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 2),
    child: pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Text(
          label,
          style: strong
              ? pw.TextStyle(font: bold, fontSize: 11)
              : const pw.TextStyle(fontSize: 9),
        ),
        pw.Text(
          value,
          style: strong
              ? pw.TextStyle(font: bold, fontSize: 11)
              : const pw.TextStyle(fontSize: 9),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (_restoringShift) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_shiftStartedAt == null) {
      return Scaffold(body: SafeArea(child: _buildShiftStart()));
    }
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _Header(
              search: _search,
              cashierName: _cashierName.text.trim(),
              shiftDuration: _shiftDuration,
              onAdmin: _openAdmin,
              onPrinter: _setupPrinter,
              onCloseShift: _closeShift,
            ),
            Expanded(
              child: Row(
                children: [
                  Expanded(child: _buildCatalog()),
                  SizedBox(width: 400, child: _buildCart()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildShiftStart() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Container(
            padding: const EdgeInsets.all(32),
            decoration: BoxDecoration(
              color: _surfaceLow,
              border: Border.all(color: _outline),
              borderRadius: BorderRadius.circular(24),
              boxShadow: const [
                BoxShadow(
                  color: Colors.black38,
                  blurRadius: 30,
                  offset: Offset(0, 14),
                ),
              ],
            ),
            child: Form(
              key: _shiftFormKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(24),
                      child: Image.asset(
                        'assets/branding/resto.png',
                        width: 112,
                        height: 112,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  const Text(
                    'بدء شيفت جديد',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'أدخل بيانات الكاشير ورصيد الدرج قبل استقبال الطلبات',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: _muted),
                  ),
                  const SizedBox(height: 28),
                  TextFormField(
                    controller: _cashierName,
                    autofocus: true,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'اسم الكاشير',
                      prefixIcon: Icon(Icons.person_outline),
                    ),
                    validator: (value) => value == null || value.trim().isEmpty
                        ? 'اكتب اسم الكاشير'
                        : null,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _openingBalance,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                    ],
                    onFieldSubmitted: (_) => _startShift(),
                    decoration: const InputDecoration(
                      labelText: 'مبلغ بداية الشيفت',
                      suffixText: 'ج.م',
                      prefixIcon: Icon(Icons.account_balance_wallet_outlined),
                    ),
                    validator: (value) {
                      final amount = double.tryParse(
                        (value ?? '').trim().replaceAll(',', '.'),
                      );
                      if (amount == null) return 'اكتب مبلغًا صحيحًا';
                      if (amount < 0) return 'المبلغ لا يمكن أن يكون سالبًا';
                      return null;
                    },
                  ),
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: _startingShift ? null : _startShift,
                    style: FilledButton.styleFrom(
                      backgroundColor: _primaryContainer,
                      foregroundColor: const Color(0xFF1A1F26),
                      padding: const EdgeInsets.symmetric(vertical: 18),
                    ),
                    icon: _startingShift
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.play_arrow_rounded),
                    label: Text(
                      _startingShift ? 'جارٍ حفظ الشيفت...' : 'ابدأ الشيفت',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _openAdmin,
                    icon: const Icon(Icons.admin_panel_settings_outlined),
                    label: const Text('الدخول إلى لوحة الإدارة'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openAdmin() async {
    final prefs = await AppDb.getInstance();
    final savedPin = prefs.safeString('admin_pin') ?? '1234';
    if (!mounted) return;
    final controller = TextEditingController();
    final allowed =
        await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('دخول لوحة الإدارة'),
            content: TextField(
              controller: controller,
              autofocus: true,
              obscureText: true,
              maxLength: 8,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: 'PIN الإدارة',
                prefixIcon: Icon(Icons.lock_outline),
              ),
              onSubmitted: (_) =>
                  Navigator.pop(context, controller.text == savedPin),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () =>
                    Navigator.pop(context, controller.text == savedPin),
                child: const Text('دخول'),
              ),
            ],
          ),
        ) ??
        false;
    controller.dispose();
    if (!allowed) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('PIN غير صحيح')));
      return;
    }
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Directionality(
          textDirection: ui.TextDirection.rtl,
          child: AdminDashboard(
            cashierName: _cashierName.text.trim(),
            openingBalance: _shiftOpeningBalance,
            shiftStartedAt: _shiftStartedAt,
            products: _products,
            categories: categories,
            addOns: _addOns,
            categoryImages: _categoryImages,
            onCatalogChanged: _saveCatalog,
            onAddOnsChanged: _saveAddOns,
            onCategoryImagesChanged: (images) async {
              final prefs = await AppDb.getInstance();
              await prefs.setString(
                'catalog_category_images',
                jsonEncode(images),
              );
              if (mounted)
                setState(() {
                  _categoryImages = Map<String, String>.of(images);
                  _imageProviderCache.clear();
                });
            },
            onSystemDataChanged: _reloadSystemData,
          ),
        ),
      ),
    );
  }

  Widget _buildCatalog() {
    return Column(
      children: [
        Container(
          height: 65,
          decoration: const BoxDecoration(
            color: _surfaceLow,
            border: Border(bottom: BorderSide(color: _outline)),
          ),
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            itemCount: categories.length,
            itemBuilder: (_, index) {
              final category = categories[index];
              final selected = category == _category;
              return InkWell(
                onTap: () => setState(() => _category = category),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 22),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: selected ? _primary : Colors.transparent,
                        width: 3,
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      if (_categoryImages.containsKey(category))
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: Image(
                            image: _imageProviderCache.putIfAbsent(
                              category,
                              () => MemoryImage(
                                base64Decode(_categoryImages[category]!),
                              ),
                            ),
                            width: 24,
                            height: 24,
                            fit: BoxFit.cover,
                          ),
                        )
                      else
                        Icon(
                          _categoryIcon(category),
                          color: selected ? _primary : _muted,
                          size: 21,
                        ),
                      const SizedBox(width: 8),
                      Text(
                        category,
                        style: TextStyle(
                          color: selected ? _primary : _muted,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth > 1000
                  ? 4
                  : constraints.maxWidth > 700
                  ? 3
                  : 2;
              return GridView.builder(
                padding: const EdgeInsets.all(20),
                itemCount: _filteredProducts.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  childAspectRatio: 1.75,
                  crossAxisSpacing: 14,
                  mainAxisSpacing: 14,
                ),
                itemBuilder: (_, index) {
                  final p = _filteredProducts[index];
                  final catB64 = _categoryImages[p.category];
                  return _ProductCard(
                    product: p,
                    onTap: () => _add(p),
                    categoryImageProvider: catB64 != null
                        ? _imageProviderCache.putIfAbsent(
                            p.category,
                            () => MemoryImage(base64Decode(catB64)),
                          )
                        : null,
                  );
                },
              );
            },
          ),
        ),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: const BoxDecoration(
            color: _surfaceLow,
            border: Border(top: BorderSide(color: _outline)),
          ),
          child: Row(
            children: [
              _ActionButton(
                icon: Icons.receipt_long,
                label: 'طلبات الوردية',
                onTap: _showShiftOrders,
              ),
            ],
          ),
        ),
      ],
    );
  }

  IconData _categoryIcon(String category) => switch (category) {
    'برجر' => Icons.lunch_dining,
    'بيتزا' => Icons.local_pizza,
    'وجبات' => Icons.restaurant,
    'مشروبات' => Icons.local_drink,
    'إضافات' => Icons.tapas,
    'الكل' => Icons.apps,
    _ => Icons.fastfood,
  };

  Widget _buildCart() {
    return Container(
      decoration: const BoxDecoration(
        color: _surfaceLow,
        border: Border(right: BorderSide(color: _outline)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Row(
                  children: [
                    const Text(
                      'ملخص الطلب',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 20,
                      ),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: _primary.withValues(alpha: .13),
                        borderRadius: BorderRadius.circular(30),
                      ),
                      child: Text(
                        '#$_orderNumber',
                        style: const TextStyle(
                          color: _primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: _surface,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: OrderType.values
                        .map(
                          (type) => Expanded(
                            child: _OrderTypeButton(
                              type: type,
                              selected: type == _orderType,
                              onTap: () => setState(() {
                                _orderType = type;
                                if (type != OrderType.delivery)
                                  _addingNewAddress = false;
                                _syncDeliveryFee();
                                _syncServiceFee();
                              }),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
                if (_orderType == OrderType.delivery) ...[
                  const SizedBox(height: 12),
                  // Phone + name share a row so the cart list keeps its room.
                  Row(
                    children: [
                  Expanded(
                    child: TextField(
                    controller: _customerPhone,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                      labelText: 'رقم الهاتف',
                      prefixIcon: Icon(Icons.phone),
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                    ),
                    onChanged: (value) {
                      final phone = _normalizePhone(value);
                      final matches = _customers.where(
                        (c) => _normalizePhone(c.phone) == phone,
                      );
                      if (matches.isNotEmpty) {
                        final c = matches.first;
                        final lastAddr = c.addresses.isNotEmpty
                            ? c.addresses.last
                            : null;
                        final matchedArea =
                            lastAddr != null && lastAddr.area.isNotEmpty
                            ? _areas
                                  .where((a) => a.name == lastAddr.area)
                                  .firstOrNull
                            : null;
                        setState(() {
                          _customerName.text = c.name;
                          _selectedArea = matchedArea;
                          _customerArea.text = lastAddr?.area ?? '';
                          _customerAddress.text = lastAddr?.name ?? '';
                          _syncDeliveryFee();
                          _addingNewAddress = false;
                        });
                      } else {
                        setState(() {
                          _customerName.clear();
                          _customerAddress.clear();
                          _customerArea.clear();
                          _selectedArea = null;
                          _syncDeliveryFee();
                          _addingNewAddress = false;
                        });
                      }
                    },
                  ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                    controller: _customerName,
                    decoration: const InputDecoration(
                      labelText: 'اسم العميل',
                      prefixIcon: Icon(Icons.person),
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                    ),
                  ),
                  ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _buildDeliveryAddressSection(),
                ],
                if (_orderType == OrderType.takeaway) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'العميل غير متواجد',
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      Switch(
                        value: _takeawayCustomerAbsent,
                        onChanged: (v) =>
                            setState(() => _takeawayCustomerAbsent = v),
                        activeThumbColor: _primary,
                      ),
                    ],
                  ),
                  if (_takeawayCustomerAbsent) ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: _customerPhone,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'رقم الهاتف (مطلوب)',
                        prefixIcon: Icon(Icons.phone),
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 12,
                        ),
                      ),
                      onChanged: (value) {
                        final phone = _normalizePhone(value);
                        final matches = _customers.where(
                          (c) => _normalizePhone(c.phone) == phone,
                        );
                        if (matches.isNotEmpty) {
                          final c = matches.first;
                          setState(() {
                            _customerName.text = c.name;
                          });
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _customerName,
                      decoration: const InputDecoration(
                        labelText: 'اسم العميل (مطلوب)',
                        prefixIcon: Icon(Icons.person),
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 12,
                        ),
                      ),
                    ),
                  ],
                ],
                if (_orderType == OrderType.dineIn) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: _customerName,
                    decoration: const InputDecoration(
                      labelText: 'اسم العميل (اختياري)',
                      prefixIcon: Icon(Icons.person_outline),
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _cart.isEmpty
                ? const _EmptyCart()
                : ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: _cart.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (_, index) {
                      final line = _cart[index];
                      return _CartCard(
                        line: line,
                        onMinus: () => _changeQuantity(line, -1),
                        onPlus: () => _changeQuantity(line, 1),
                        onDelete: () => setState(() => _cart.remove(line)),
                        onAddOns: () => _editLineAddOns(line),
                        onNote: () => _editLineNote(line),
                      );
                    },
                  ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
            decoration: const BoxDecoration(
              color: _surfaceHigh,
              borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
            ),
            child: Column(
              children: [
                TextField(
                  controller: _orderNote,
                  minLines: 1,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    hintText: 'ملاحظات عامة على الطلب',
                    hintStyle: TextStyle(color: _muted),
                    prefixIcon: Icon(Icons.notes_outlined),
                    isDense: true,
                    fillColor: _surface,
                  ),
                ),
                const SizedBox(height: 10),
                _TotalRow(label: 'المجموع الفرعي', value: _subtotal),
                if (_orderType == OrderType.dineIn) ...[
                  const SizedBox(height: 8),
                  _EditableFeeField(
                    label: 'رسوم الخدمة',
                    controller: _serviceFeeCtrl,
                    onChanged: (value) => setState(
                      () => _serviceOverride = double.tryParse(value) ?? 0,
                    ),
                  ),
                ],
                if (_orderType == OrderType.delivery) ...[
                  const SizedBox(height: 8),
                  _EditableFeeField(
                    label: 'رسوم التوصيل',
                    controller: _deliveryFeeCtrl,
                    onChanged: (value) => setState(
                      () => _deliveryOverride = double.tryParse(value) ?? 0,
                    ),
                  ),
                ],
                const Divider(height: 24),
                Row(
                  children: [
                    const Text(
                      'الإجمالي',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 20,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${_total.toStringAsFixed(2)} ج.م',
                      style: const TextStyle(
                        color: Color(0xFFD6E5F7),
                        fontWeight: FontWeight.bold,
                        fontSize: 24,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _cart.isEmpty || _saving ? null : _confirmOrder,
                    style: FilledButton.styleFrom(
                      backgroundColor: _primaryContainer,
                      foregroundColor: const Color(0xFF1A1F26),
                      disabledBackgroundColor: _surfaceHighest,
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                    icon: _saving
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.check_circle),
                    label: const Text(
                      'تأكيد الطلب',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _RestaurantAdminSection {
  dashboard('الرئيسية', Icons.dashboard_rounded),
  orders('الطلبات', Icons.receipt_long_rounded),
  shifts('الشيفتات', Icons.schedule_rounded),
  products('المنتجات', Icons.restaurant_menu_rounded),
  categories('الأصناف', Icons.category_rounded),
  addOns('الإضافات', Icons.add_circle_outline_rounded),
  customers('العملاء', Icons.people_outline_rounded),
  areas('المناطق', Icons.location_on_outlined),
  expenses('المصروفات', Icons.payments_outlined),
  reports('التقارير', Icons.insights_rounded),
  settings('إعدادات المطعم', Icons.settings_rounded);

  const _RestaurantAdminSection(this.label, this.icon);
  final String label;
  final IconData icon;
}

class AdminDashboard extends StatefulWidget {
  const AdminDashboard({
    super.key,
    required this.cashierName,
    required this.openingBalance,
    required this.shiftStartedAt,
    required this.products,
    required this.categories,
    required this.addOns,
    required this.categoryImages,
    required this.onCatalogChanged,
    required this.onAddOnsChanged,
    required this.onCategoryImagesChanged,
    required this.onSystemDataChanged,
  });

  final String cashierName;
  final double openingBalance;
  final DateTime? shiftStartedAt;
  final List<Product> products;
  final List<String> categories;
  final List<AddOn> addOns;
  final Map<String, String> categoryImages;
  final Future<void> Function(List<Product>, List<String>) onCatalogChanged;
  final Future<void> Function(List<AddOn>) onAddOnsChanged;
  final Future<void> Function(Map<String, String>) onCategoryImagesChanged;
  final Future<void> Function() onSystemDataChanged;

  @override
  State<AdminDashboard> createState() => _AdminDashboardState();
}

class _AdminDashboardState extends State<AdminDashboard> {
  List<Map<String, dynamic>> _orders = [];
  List<Map<String, dynamic>> _allOrders = [];
  List<Map<String, dynamic>> _shifts = [];
  List<Map<String, dynamic>> _expenses = [];
  List<Customer> _customers = [];
  List<DeliveryArea> _areas = [];
  late List<Product> _products;
  late List<String> _categories;
  late List<AddOn> _addOns;
  late Map<String, String> _categoryImages;
  final Map<String, MemoryImage> _imageProviderCache = {};
  bool _loading = true;
  Timer? _timer;
  _RestaurantAdminSection _section = _RestaurantAdminSection.dashboard;
  String _restaurantName = 'RestoPOS';
  String _restaurantAddress = '';
  String _restaurantPhones = '';
  String _commercialRegister = '';
  String _taxNumber = '';
  String? _restaurantLogoBase64;
  final _settingsName = TextEditingController();
  final _settingsAddress = TextEditingController();
  final _settingsPhones = TextEditingController();
  final _newPhoneNumber = TextEditingController();
  List<String> _phoneNumbers = [];
  final _settingsCommercial = TextEditingController();
  final _settingsTax = TextEditingController();
  DateTime _settingsDateTime = _appNow();

  @override
  void initState() {
    super.initState();
    _products = List<Product>.of(widget.products);
    _categories = List<String>.of(
      widget.categories.where((value) => value != 'الكل'),
    );
    _addOns = List<AddOn>.of(widget.addOns);
    _categoryImages = Map<String, String>.of(widget.categoryImages);
    _loadOrders();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && _section == _RestaurantAdminSection.dashboard)
        setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _settingsName.dispose();
    _settingsAddress.dispose();
    _settingsPhones.dispose();
    _newPhoneNumber.dispose();
    _settingsCommercial.dispose();
    _settingsTax.dispose();
    super.dispose();
  }

  Future<void> _loadOrders() async {
    try {
      final prefs = await AppDb.getInstance();
      final shiftKey = widget.shiftStartedAt?.toIso8601String();
      final decoded = await prefs.getOrders();
      final orders = shiftKey == null
          ? decoded
          : decoded
                .where((order) => order['shiftStartedAt'] == shiftKey)
                .toList();
      final shifts = _decodeMaps(prefs.safeStringList('cashier_shifts'));
      final expenses = _decodeMaps(prefs.safeStringList('restaurant_expenses'));
      final customers = (await prefs.getCustomers())
          .map(Customer.fromJson)
          .where((customer) => customer.phone.isNotEmpty)
          .toList();
      final areas = (await prefs.getDeliveryAreas())
          .map(DeliveryArea.fromJson)
          .where((area) => area.name.isNotEmpty)
          .toList();
      final restaurantName = prefs.safeString('restaurant_name') ?? 'RestoPOS';
      final restaurantAddress = prefs.safeString('restaurant_address') ?? '';
      final phoneNumbers = _savedPhoneNumbers(prefs);
      final restaurantPhones = phoneNumbers.join(' / ');
      final commercialRegister = prefs.safeString('commercial_register') ?? '';
      final taxNumber = prefs.safeString('tax_number') ?? '';
      final restaurantLogo = prefs.safeString('restaurant_logo_base64');
      if (!mounted) return;
      setState(() {
        _orders = orders;
        _allOrders = decoded;
        _shifts = shifts;
        _expenses = expenses;
        _customers = customers;
        _areas = areas;
        _restaurantName = restaurantName;
        _restaurantAddress = restaurantAddress;
        _restaurantPhones = restaurantPhones;
        _commercialRegister = commercialRegister;
        _taxNumber = taxNumber;
        _restaurantLogoBase64 = restaurantLogo;
        _settingsName.text = restaurantName;
        _settingsAddress.text = restaurantAddress;
        _settingsPhones.text = restaurantPhones;
        _phoneNumbers = phoneNumbers;
        _settingsCommercial.text = commercialRegister;
        _settingsTax.text = taxNumber;
        _settingsDateTime = _appNow();
        _loading = false;
      });
    } catch (error, stack) {
      debugPrint('Admin data load failed: $error $stack');
      if (!mounted) return;
      setState(() {
        _loading = false;
      });
    }
  }

  double get _sales => _orders.fold(
    0.0,
    (sum, order) => sum + (order['total'] as num).toDouble(),
  );

  String get _duration {
    final startedAt = widget.shiftStartedAt;
    if (startedAt == null) return 'لا يوجد شيفت مفتوح';
    final value = _appNow().difference(startedAt);
    String two(int number) => number.toString().padLeft(2, '0');
    return '${two(value.inHours)}:${two(value.inMinutes.remainder(60))}:${two(value.inSeconds.remainder(60))}';
  }

  Future<void> _addCategory() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('إضافة صنف جديد'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'اسم الصنف'),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('إضافة'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty || _categories.contains(name)) return;
    setState(() => _categories.add(name));
    await widget.onCatalogChanged(_products, _categories);
  }

  String _excelText(Data? cell) {
    final value = cell?.value;
    if (value == null) return '';
    if (value is TextCellValue) {
      try {
        final text = (value.value as dynamic).text;
        if (text is String) return text.trim();
      } catch (_) {}
    }
    if (value is IntCellValue) return value.value.toString();
    if (value is DoubleCellValue) return value.value.toString();
    return value.toString().trim();
  }

  Future<void> _exportCatalogToExcel({required bool products}) async {
    try {
      final workbook = Excel.createExcel();
      final sheetName = products ? 'المنتجات' : 'الأصناف';
      final sheet = workbook[sheetName];
      workbook.delete('Sheet1');
      sheet.isRTL = true;
      final headers = products
          ? const [
              'رقم المنتج',
              'اسم المنتج',
              'الصنف',
              'السعر',
              'الوصف',
              'نوع البيع',
            ]
          : const ['اسم الصنف', 'عدد المنتجات'];
      sheet.appendRow(
        headers.map<CellValue>((value) => TextCellValue(value)).toList(),
      );
      if (products) {
        for (final product in _sortedProducts) {
          sheet.appendRow([
            IntCellValue(product.id),
            TextCellValue(product.name),
            TextCellValue(product.category),
            DoubleCellValue(product.price),
            TextCellValue(product.description),
            TextCellValue(product.soldByWeight ? 'بالوزن' : 'بالقطعة'),
          ]);
        }
        sheet.setColumnWidth(0, 14);
        sheet.setColumnWidth(1, 28);
        sheet.setColumnWidth(2, 22);
        sheet.setColumnWidth(3, 14);
        sheet.setColumnWidth(4, 38);
        sheet.setColumnWidth(5, 16);
      } else {
        for (final category in _categories) {
          final count = _products
              .where((product) => product.category == category)
              .length;
          sheet.appendRow([TextCellValue(category), IntCellValue(count)]);
        }
        sheet.setColumnWidth(0, 30);
        sheet.setColumnWidth(1, 18);
      }
      final headerStyle = CellStyle(
        bold: true,
        fontColorHex: ExcelColor.white,
        backgroundColorHex: ExcelColor.fromHexString('#F58220'),
        horizontalAlign: HorizontalAlign.Center,
        verticalAlign: VerticalAlign.Center,
      );
      for (var column = 0; column < headers.length; column++) {
        sheet
                .cell(
                  CellIndex.indexByColumnRow(columnIndex: column, rowIndex: 0),
                )
                .cellStyle =
            headerStyle;
      }
      final encoded = workbook.encode();
      if (encoded == null) throw StateError('تعذر إنشاء ملف Excel');
      final date = DateFormat('yyyy-MM-dd', 'en').format(_appNow());
      final fileName = products
          ? 'RestoPOS-Products-$date.xlsx'
          : 'RestoPOS-Categories-$date.xlsx';
      final path = await fp.FilePicker.saveFile(
        dialogTitle: products ? 'حفظ شيت المنتجات' : 'حفظ شيت الأصناف',
        fileName: fileName,
        type: fp.FileType.custom,
        allowedExtensions: const ['xlsx'],
        bytes: Uint8List.fromList(encoded),
        lockParentWindow: true,
      );
      if (path == null || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'تم حفظ شيت ${products ? 'المنتجات' : 'الأصناف'} بنجاح',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('تعذر تصدير Excel'),
          content: Text('$error'),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('حسنًا'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _importCatalogFromExcel() async {
    final picked = await fp.FilePicker.pickFiles(
      type: fp.FileType.custom,
      allowedExtensions: const ['xlsx'],
      withData: true,
    );
    if (picked == null) return;
    try {
      final file = picked.files.single;
      final bytes =
          file.bytes ??
          (file.path == null ? null : await File(file.path!).readAsBytes());
      if (bytes == null) throw const FormatException('تعذر قراءة الملف');
      final workbook = Excel.decodeBytes(bytes);
      Sheet? sheet;
      Map<String, int> headersFor(Sheet value) {
        final result = <String, int>{};
        if (value.rows.isEmpty) return result;
        for (var i = 0; i < value.rows.first.length; i++) {
          result[_excelText(
                value.rows.first[i],
              ).toLowerCase().replaceAll(' ', '')] =
              i;
        }
        return result;
      }

      var restoredCategories = 0;
      for (final entry in workbook.tables.entries) {
        final candidate = entry.value;
        if (candidate.rows.isEmpty) continue;
        final candidateHeaders = headersFor(candidate);
        final hasProductColumns =
            candidateHeaders.keys.any(
              (key) => [
                'اسمالمنتج',
                'المنتج',
                'namear',
                'name',
                'productname',
              ].contains(key),
            ) &&
            candidateHeaders.keys.any(
              (key) => ['السعر', 'price'].contains(key),
            );
        if (hasProductColumns && sheet == null) sheet = candidate;
        final isCategorySheet =
            entry.key.toLowerCase().contains('categor') ||
            entry.key.contains('صنف') ||
            entry.key.contains('قسم');
        if (isCategorySheet) {
          final categoryIndex =
              candidateHeaders['اسمالصنف'] ??
              candidateHeaders['الصنف'] ??
              candidateHeaders['category'] ??
              candidateHeaders['name'] ??
              0;
          for (final row in candidate.rows.skip(1)) {
            if (categoryIndex >= row.length) continue;
            final category = _excelText(row[categoryIndex]);
            if (category.isNotEmpty && !_categories.contains(category)) {
              _categories.add(category);
              restoredCategories++;
            }
          }
        }
      }
      if (sheet == null) {
        if (restoredCategories == 0)
          throw const FormatException(
            'لم يتم العثور على Sheet للأصناف أو المنتجات',
          );
        await widget.onCatalogChanged(_products, _categories);
        if (mounted)
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('تم استرداد $restoredCategories صنف')),
          );
        return;
      }
      final headers = headersFor(sheet);
      int? column(List<String> names) {
        for (final name in names) {
          final index = headers[name.toLowerCase().replaceAll(' ', '')];
          if (index != null) return index;
        }
        return null;
      }

      final nameColumn = column([
        'اسم المنتج',
        'المنتج',
        'nameAr',
        'name',
        'productname',
      ]);
      final categoryColumn = column(['الصنف', 'القسم', 'category']);
      final priceColumn = column(['السعر', 'price']);
      final descriptionColumn = column(['الوصف', 'description']);
      final saleTypeColumn = column(['نوع البيع', 'type', 'saletype']);
      if (nameColumn == null || categoryColumn == null || priceColumn == null) {
        throw const FormatException(
          'الأعمدة المطلوبة: اسم المنتج، الصنف، السعر. الوصف اختياري.',
        );
      }
      final imported = <Product>[];
      var skipped = 0;
      var nextId = _products.isEmpty
          ? 1
          : _products.map((item) => item.id).reduce((a, b) => a > b ? a : b) +
                1;
      for (final row in sheet.rows.skip(1)) {
        String read(int? index) =>
            index == null || index >= row.length ? '' : _excelText(row[index]);
        final name = read(nameColumn);
        final category = read(categoryColumn);
        final price = double.tryParse(read(priceColumn).replaceAll(',', '.'));
        if (name.isEmpty || category.isEmpty || price == null || price < 0) {
          skipped++;
          continue;
        }
        if (_products.any(
              (product) =>
                  product.name.toLowerCase() == name.toLowerCase() &&
                  product.category == category,
            ) ||
            imported.any(
              (product) =>
                  product.name.toLowerCase() == name.toLowerCase() &&
                  product.category == category,
            )) {
          skipped++;
          continue;
        }
        if (!_categories.contains(category)) _categories.add(category);
        final saleType = read(saleTypeColumn).toLowerCase();
        final soldByWeight = saleType.contains('وزن') || saleType == 'weight';
        imported.add(
          Product(
            nextId++,
            name,
            read(descriptionColumn),
            category,
            price,
            _iconForCategory(category),
            soldByWeight: soldByWeight,
          ),
        );
      }
      if (imported.isEmpty && restoredCategories == 0)
        throw const FormatException('لا توجد صفوف صالحة للاستيراد');
      setState(() => _products.addAll(imported));
      await widget.onCatalogChanged(_products, _categories);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'تم استرداد $restoredCategories صنف و${imported.length} منتج${skipped > 0 ? '، وتجاهل $skipped صف غير صالح' : ''}',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('تعذر استيراد Excel'),
          content: Text('$error'),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('حسنًا'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _addProduct() async {
    if (_categories.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('أضف صنفًا أولًا')));
      return;
    }
    final name = TextEditingController();
    final description = TextEditingController();
    final price = TextEditingController();
    String category = _categories.first;
    var soldByWeight = false;
    var sizes = <ProductSize>[];
    String? newImage;
    final product = await showDialog<Product>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('إضافة منتج جديد'),
          content: SizedBox(
            width: 430,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: name,
                    autofocus: true,
                    decoration: const InputDecoration(labelText: 'اسم المنتج'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: description,
                    decoration: const InputDecoration(labelText: 'الوصف'),
                  ),
                  const SizedBox(height: 12),
                  if (sizes.isEmpty)
                    TextField(
                      controller: price,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                      ],
                      decoration: InputDecoration(
                        labelText: soldByWeight ? 'سعر الكيلو' : 'سعر القطعة',
                        suffixText: 'ج.م',
                      ),
                    ),
                  const SizedBox(height: 12),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(
                        value: false,
                        icon: Icon(Icons.numbers),
                        label: Text('بالقطعة'),
                      ),
                      ButtonSegment(
                        value: true,
                        icon: Icon(Icons.scale_outlined),
                        label: Text('بالوزن'),
                      ),
                    ],
                    selected: {soldByWeight},
                    onSelectionChanged: (value) =>
                        setDialogState(() => soldByWeight = value.first),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: category,
                    decoration: const InputDecoration(labelText: 'الصنف'),
                    items: _categories
                        .map(
                          (value) => DropdownMenuItem(
                            value: value,
                            child: Text(value),
                          ),
                        )
                        .toList(),
                    onChanged: (value) =>
                        setDialogState(() => category = value!),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      const Text(
                        'صورة المنتج',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      const Spacer(),
                      GestureDetector(
                        onTap: () async {
                          final picked = await fp.FilePicker.pickFiles(
                            type: fp.FileType.image,
                            withData: true,
                            lockParentWindow: true,
                          );
                          if (picked == null || picked.files.isEmpty) return;
                          final bytes =
                              picked.files.first.bytes ??
                              (picked.files.first.path != null
                                  ? await File(
                                      picked.files.first.path!,
                                    ).readAsBytes()
                                  : null);
                          if (bytes == null || bytes.isEmpty) return;
                          setDialogState(() => newImage = base64Encode(bytes));
                        },
                        child: Container(
                          width: 56,
                          height: 56,
                          decoration: BoxDecoration(
                            color: _surfaceHigh,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: _outline),
                          ),
                          child: newImage != null
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(9),
                                  child: Image.memory(
                                    base64Decode(newImage!),
                                    fit: BoxFit.cover,
                                    width: 56,
                                    height: 56,
                                  ),
                                )
                              : const Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.camera_alt,
                                      color: _muted,
                                      size: 20,
                                    ),
                                    Text(
                                      'إضافة',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: _muted,
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                      ),
                      if (newImage != null) ...[
                        const SizedBox(width: 6),
                        GestureDetector(
                          onTap: () => setDialogState(() => newImage = null),
                          child: const Icon(
                            Icons.close,
                            size: 18,
                            color: _danger,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      const Text(
                        'الأحجام',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(
                          Icons.add_circle_outline,
                          color: _primary,
                        ),
                        tooltip: 'إضافة حجم',
                        onPressed: () async {
                          final sizeName = TextEditingController();
                          final sizePrice = TextEditingController();
                          final added = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              backgroundColor: _surfaceHigh,
                              title: const Text('إضافة حجم'),
                              content: SizedBox(
                                width: 300,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    TextField(
                                      controller: sizeName,
                                      decoration: const InputDecoration(
                                        labelText:
                                            'اسم الحجم (مثل: صغير، متوسط، كبير)',
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    TextField(
                                      controller: sizePrice,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                            decimal: true,
                                          ),
                                      inputFormatters: [
                                        FilteringTextInputFormatter.allow(
                                          RegExp(r'[0-9.,]'),
                                        ),
                                      ],
                                      decoration: const InputDecoration(
                                        labelText: 'السعر',
                                        suffixText: 'ج.م',
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx, false),
                                  child: const Text('إلغاء'),
                                ),
                                FilledButton(
                                  onPressed: () {
                                    if (sizeName.text.trim().isEmpty ||
                                        sizePrice.text.trim().isEmpty)
                                      return;
                                    Navigator.pop(ctx, true);
                                  },
                                  child: const Text('إضافة'),
                                ),
                              ],
                            ),
                          );
                          if (added == true) {
                            final p =
                                double.tryParse(
                                  sizePrice.text.trim().replaceAll(',', '.'),
                                ) ??
                                0;
                            setDialogState(
                              () => sizes.add(
                                ProductSize(
                                  name: sizeName.text.trim(),
                                  price: p,
                                ),
                              ),
                            );
                          }
                        },
                      ),
                    ],
                  ),
                  if (sizes.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    ...sizes.asMap().entries.map((entry) {
                      final i = entry.key;
                      final s = entry.value;
                      return Card(
                        margin: const EdgeInsets.only(bottom: 4),
                        child: ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                          ),
                          title: Text(
                            s.name,
                            style: const TextStyle(fontSize: 13),
                          ),
                          subtitle: Text(
                            '${_fmtPrice(s.price)} ج.م',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: IconButton(
                            icon: const Icon(
                              Icons.delete_outline,
                              size: 18,
                              color: _danger,
                            ),
                            onPressed: () =>
                                setDialogState(() => sizes.removeAt(i)),
                          ),
                        ),
                      );
                    }),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                final parsedPrice =
                    double.tryParse(price.text.trim().replaceAll(',', '.')) ??
                    0;
                if (name.text.trim().isEmpty) return;
                if (sizes.isEmpty && (parsedPrice < 0)) return;
                final nextId = _products.isEmpty
                    ? 1
                    : _products
                              .map((item) => item.id)
                              .reduce((a, b) => a > b ? a : b) +
                          1;
                Navigator.pop(
                  context,
                  Product(
                    nextId,
                    name.text.trim(),
                    description.text.trim(),
                    category,
                    parsedPrice,
                    _iconForCategory(category),
                    soldByWeight: soldByWeight,
                    sizes: sizes,
                    imageBase64: newImage,
                  ),
                );
              },
              child: const Text('حفظ المنتج'),
            ),
          ],
        ),
      ),
    );
    name.dispose();
    description.dispose();
    price.dispose();
    if (product == null) return;
    setState(() {
      _products.add(product);
      _imageProviderCache.remove('product_${product.id}');
    });
    await widget.onCatalogChanged(_products, _categories);
  }

  Future<void> _editProduct(Product product) async {
    final name = TextEditingController(text: product.name);
    final description = TextEditingController(text: product.description);
    final price = TextEditingController(text: product.price.toStringAsFixed(2));
    var category = product.category;
    var soldByWeight = product.soldByWeight;
    var sizes = List<ProductSize>.from(product.sizes);
    var newImage = product.imageBase64;
    String? error;
    final updated = await showDialog<Product>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: const Text('تعديل المنتج'),
          content: SizedBox(
            width: 430,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: name,
                    autofocus: true,
                    decoration: const InputDecoration(labelText: 'اسم المنتج'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: description,
                    decoration: const InputDecoration(labelText: 'الوصف'),
                  ),
                  const SizedBox(height: 12),
                  if (sizes.isEmpty)
                    TextField(
                      controller: price,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                      ],
                      decoration: InputDecoration(
                        labelText: soldByWeight ? 'سعر الكيلو' : 'سعر القطعة',
                        suffixText: 'ج.م',
                      ),
                    ),
                  const SizedBox(height: 12),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(
                        value: false,
                        icon: Icon(Icons.numbers),
                        label: Text('بالقطعة'),
                      ),
                      ButtonSegment(
                        value: true,
                        icon: Icon(Icons.scale_outlined),
                        label: Text('بالوزن'),
                      ),
                    ],
                    selected: {soldByWeight},
                    onSelectionChanged: (value) =>
                        refresh(() => soldByWeight = value.first),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: category,
                    decoration: const InputDecoration(labelText: 'الصنف'),
                    items: _categories
                        .map(
                          (value) => DropdownMenuItem(
                            value: value,
                            child: Text(value),
                          ),
                        )
                        .toList(),
                    onChanged: (value) => refresh(() => category = value!),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      const Text(
                        'صورة المنتج',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      const Spacer(),
                      GestureDetector(
                        onTap: () async {
                          final picked = await fp.FilePicker.pickFiles(
                            type: fp.FileType.image,
                            withData: true,
                            lockParentWindow: true,
                          );
                          if (picked == null || picked.files.isEmpty) return;
                          final bytes =
                              picked.files.first.bytes ??
                              (picked.files.first.path != null
                                  ? await File(
                                      picked.files.first.path!,
                                    ).readAsBytes()
                                  : null);
                          if (bytes == null || bytes.isEmpty) return;
                          refresh(() => newImage = base64Encode(bytes));
                        },
                        child: Container(
                          width: 56,
                          height: 56,
                          decoration: BoxDecoration(
                            color: _surfaceHigh,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: _outline),
                          ),
                          child: newImage != null
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(9),
                                  child: Image.memory(
                                    base64Decode(newImage!),
                                    fit: BoxFit.cover,
                                    width: 56,
                                    height: 56,
                                  ),
                                )
                              : const Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.camera_alt,
                                      color: _muted,
                                      size: 20,
                                    ),
                                    Text(
                                      'إضافة',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: _muted,
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                      ),
                      if (newImage != null) ...[
                        const SizedBox(width: 6),
                        GestureDetector(
                          onTap: () => refresh(() => newImage = null),
                          child: const Icon(
                            Icons.close,
                            size: 18,
                            color: _danger,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      const Text(
                        'الأحجام',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(
                          Icons.add_circle_outline,
                          color: _primary,
                        ),
                        tooltip: 'إضافة حجم',
                        onPressed: () async {
                          final sizeName = TextEditingController();
                          final sizePrice = TextEditingController();
                          final added = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              backgroundColor: _surfaceHigh,
                              title: const Text('إضافة حجم'),
                              content: SizedBox(
                                width: 300,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    TextField(
                                      controller: sizeName,
                                      decoration: const InputDecoration(
                                        labelText:
                                            'اسم الحجم (مثل: صغير، متوسط، كبير)',
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    TextField(
                                      controller: sizePrice,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                            decimal: true,
                                          ),
                                      inputFormatters: [
                                        FilteringTextInputFormatter.allow(
                                          RegExp(r'[0-9.,]'),
                                        ),
                                      ],
                                      decoration: const InputDecoration(
                                        labelText: 'السعر',
                                        suffixText: 'ج.م',
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx, false),
                                  child: const Text('إلغاء'),
                                ),
                                FilledButton(
                                  onPressed: () {
                                    if (sizeName.text.trim().isEmpty ||
                                        sizePrice.text.trim().isEmpty)
                                      return;
                                    Navigator.pop(ctx, true);
                                  },
                                  child: const Text('إضافة'),
                                ),
                              ],
                            ),
                          );
                          if (added == true) {
                            final p =
                                double.tryParse(
                                  sizePrice.text.trim().replaceAll(',', '.'),
                                ) ??
                                0;
                            refresh(
                              () => sizes.add(
                                ProductSize(
                                  name: sizeName.text.trim(),
                                  price: p,
                                ),
                              ),
                            );
                          }
                        },
                      ),
                    ],
                  ),
                  if (sizes.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    ...sizes.asMap().entries.map((entry) {
                      final i = entry.key;
                      final s = entry.value;
                      return Card(
                        margin: const EdgeInsets.only(bottom: 4),
                        child: ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                          ),
                          title: Text(
                            s.name,
                            style: const TextStyle(fontSize: 13),
                          ),
                          subtitle: Text(
                            '${_fmtPrice(s.price)} ج.م',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: IconButton(
                            icon: const Icon(
                              Icons.delete_outline,
                              size: 18,
                              color: _danger,
                            ),
                            onPressed: () => refresh(() => sizes.removeAt(i)),
                          ),
                        ),
                      );
                    }),
                  ],
                  if (error != null) ...[
                    const SizedBox(height: 10),
                    Text(error!, style: const TextStyle(color: _danger)),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                final newName = name.text.trim();
                final parsedPrice =
                    double.tryParse(price.text.trim().replaceAll(',', '.')) ??
                    0;
                final duplicate = _products.any(
                  (item) =>
                      item.id != product.id &&
                      item.category == category &&
                      item.name.toLowerCase() == newName.toLowerCase(),
                );
                if (newName.isEmpty) {
                  refresh(() => error = 'اكتب اسمًا صحيحًا');
                  return;
                }
                if (sizes.isEmpty && parsedPrice < 0) {
                  refresh(() => error = 'اكتب سعرًا صحيحًا');
                  return;
                }
                if (duplicate) {
                  refresh(() => error = 'يوجد منتج بنفس الاسم داخل هذا الصنف');
                  return;
                }
                Navigator.pop(
                  context,
                  Product(
                    product.id,
                    newName,
                    description.text.trim(),
                    category,
                    parsedPrice,
                    _iconForCategory(category),
                    soldByWeight: soldByWeight,
                    sizes: sizes,
                    imageBase64: newImage,
                  ),
                );
              },
              child: const Text('حفظ التعديلات'),
            ),
          ],
        ),
      ),
    );
    name.dispose();
    description.dispose();
    price.dispose();
    if (updated == null) return;
    setState(() {
      final index = _products.indexWhere((item) => item.id == product.id);
      if (index != -1) _products[index] = updated;
      _imageProviderCache.remove('product_${product.id}');
    });
    await widget.onCatalogChanged(_products, _categories);
  }

  Future<void> _editCategory(String category) async {
    final controller = TextEditingController(text: category);
    String? error;
    var newImage = _categoryImages[category];
    final result = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: const Text('تعديل الصنف'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    GestureDetector(
                      onTap: () async {
                        final picked = await fp.FilePicker.pickFiles(
                          type: fp.FileType.image,
                          withData: true,
                          lockParentWindow: true,
                        );
                        if (picked == null || picked.files.isEmpty) return;
                        final bytes =
                            picked.files.first.bytes ??
                            (picked.files.first.path != null
                                ? await File(
                                    picked.files.first.path!,
                                  ).readAsBytes()
                                : null);
                        if (bytes == null || bytes.isEmpty) return;
                        refresh(() => newImage = base64Encode(bytes));
                      },
                      child: Container(
                        width: 64,
                        height: 64,
                        decoration: BoxDecoration(
                          color: _surfaceHigh,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: _outline),
                          image: newImage != null
                              ? DecorationImage(
                                  image: MemoryImage(base64Decode(newImage!)),
                                  fit: BoxFit.cover,
                                )
                              : null,
                        ),
                        child: newImage == null
                            ? Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: const [
                                  Icon(
                                    Icons.camera_alt,
                                    color: _muted,
                                    size: 22,
                                  ),
                                  Text(
                                    'صورة',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: _muted,
                                    ),
                                  ),
                                ],
                              )
                            : Align(
                                alignment: Alignment.bottomRight,
                                child: Container(
                                  padding: const EdgeInsets.all(2),
                                  decoration: BoxDecoration(
                                    color: _primary,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: const Icon(
                                    Icons.camera_alt,
                                    size: 12,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (newImage != null &&
                              newImage != _categoryImages[category])
                            TextButton.icon(
                              onPressed: () => refresh(() => newImage = null),
                              icon: const Icon(Icons.delete_outline, size: 16),
                              label: const Text(
                                'حذف الصورة',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          const Text(
                            'اضغط لاختيار صورة للصنف',
                            style: TextStyle(fontSize: 12, color: _muted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'اسم الصنف الجديد',
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 10),
                  Text(error!, style: const TextStyle(color: _danger)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                final value = controller.text.trim();
                if (value.isEmpty) {
                  refresh(() => error = 'اكتب اسم الصنف');
                  return;
                }
                if (_categories.any(
                  (item) =>
                      item != category &&
                      item.toLowerCase() == value.toLowerCase(),
                )) {
                  refresh(() => error = 'يوجد صنف بهذا الاسم بالفعل');
                  return;
                }
                Navigator.pop(context, value);
              },
              child: const Text('حفظ التعديل'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (result == null || result == category) {
      if (newImage != _categoryImages[category]) {
        setState(() {
          _imageProviderCache.remove(category);
          if (newImage != null) {
            _categoryImages[category] = newImage!;
          } else {
            _categoryImages.remove(category);
          }
        });
        await widget.onCategoryImagesChanged(_categoryImages);
      }
      return;
    }
    final oldImage = _categoryImages[category];
    setState(() {
      final categoryIndex = _categories.indexOf(category);
      if (categoryIndex != -1) _categories[categoryIndex] = result;
      _categoryImages.remove(category);
      _imageProviderCache.remove(category);
      if (newImage != null) _categoryImages[result] = newImage!;
      _products = _products
          .map(
            (product) => product.category == category
                ? Product(
                    product.id,
                    product.name,
                    product.description,
                    result,
                    product.price,
                    _iconForCategory(result),
                    soldByWeight: product.soldByWeight,
                    sizes: product.sizes,
                    imageBase64: product.imageBase64,
                  )
                : product,
          )
          .toList();
    });
    await widget.onCatalogChanged(_products, _categories);
    if (oldImage != newImage)
      await widget.onCategoryImagesChanged(_categoryImages);
    final prefs = await AppDb.getInstance();
    final configs = (prefs.safeStringList('printer_configs') ?? []).map((
      value,
    ) {
      final config = jsonDecode(value) as Map<String, dynamic>;
      final assigned = (config['categories'] as List<dynamic>? ?? [])
          .cast<String>();
      config['categories'] = assigned
          .map((value) => value == category ? result : value)
          .toList();
      return jsonEncode(config);
    }).toList();
    await prefs.setStringList('printer_configs', configs);
    await widget.onSystemDataChanged();
  }

  Future<bool> _confirmDelete(String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('تأكيد الحذف'),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.red.shade700,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('حذف'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _deleteProduct(Product product) async {
    if (!await _confirmDelete('هل تريد حذف المنتج «${product.name}»؟')) return;
    setState(() => _products.removeWhere((item) => item.id == product.id));
    await widget.onCatalogChanged(_products, _categories);
  }

  Future<void> _deleteCategory(String category) async {
    if (_products.any((product) => product.category == category)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('لا يمكن حذف الصنف قبل حذف المنتجات الموجودة داخله'),
        ),
      );
      return;
    }
    if (!await _confirmDelete('هل تريد حذف الصنف «$category»؟')) return;
    setState(() {
      _categories.remove(category);
      _categoryImages.remove(category);
      _imageProviderCache.remove(category);
    });
    await widget.onCatalogChanged(_products, _categories);
    await widget.onCategoryImagesChanged(_categoryImages);
  }

  List<Product> get _sortedProducts {
    final result = List<Product>.of(_products);
    result.sort((a, b) {
      final category = a.category.compareTo(b.category);
      return category != 0 ? category : a.name.compareTo(b.name);
    });
    return result;
  }

  MemoryImage? _categoryImageProvider(String category) {
    final b64 = _categoryImages[category];
    if (b64 == null) return null;
    return _imageProviderCache.putIfAbsent(
      category,
      () => MemoryImage(base64Decode(b64)),
    );
  }

  MemoryImage? _productImageProvider(Product product) {
    if (product.imageBase64 == null) return null;
    return _imageProviderCache.putIfAbsent(
      'product_${product.id}',
      () => MemoryImage(base64Decode(product.imageBase64!)),
    );
  }

  Widget _buildProducts([VoidCallback? refresh]) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        alignment: WrapAlignment.end,
        spacing: 10,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: () => _exportCatalogToExcel(products: true),
            icon: const Icon(Icons.download_outlined),
            label: const Text('تنزيل شيت المنتجات'),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              await _importCatalogFromExcel();
              refresh?.call();
            },
            icon: const Icon(Icons.upload_file_outlined),
            label: const Text('استرداد من Excel'),
          ),
          FilledButton.icon(
            onPressed: () async {
              await _addProduct();
              refresh?.call();
            },
            icon: const Icon(Icons.add),
            label: const Text('إضافة منتج'),
          ),
        ],
      ),
      const SizedBox(height: 10),
      Expanded(
        child: _products.isEmpty
            ? const Center(child: Text('لا توجد منتجات'))
            : ListView.separated(
                itemCount: _sortedProducts.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, index) {
                  final sorted = _sortedProducts;
                  final product = sorted[index];
                  final showCategory =
                      index == 0 ||
                      sorted[index - 1].category != product.category;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (showCategory)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 18, 12, 8),
                          child: Row(
                            children: [
                              if (_categoryImages.containsKey(product.category))
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: Image(
                                    image: _categoryImageProvider(
                                      product.category,
                                    )!,
                                    width: 28,
                                    height: 28,
                                    fit: BoxFit.cover,
                                  ),
                                )
                              else
                                Icon(
                                  _iconForCategory(product.category),
                                  color: _primary,
                                ),
                              const SizedBox(width: 8),
                              Text(
                                product.category,
                                style: const TextStyle(
                                  color: _primary,
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const Spacer(),
                              Text(
                                '${sorted.where((item) => item.category == product.category).length} منتج',
                                style: const TextStyle(color: _muted),
                              ),
                            ],
                          ),
                        ),
                      ListTile(
                        leading: product.imageBase64 != null
                            ? ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Image(
                                  image: _productImageProvider(product)!,
                                  width: 40,
                                  height: 40,
                                  fit: BoxFit.cover,
                                ),
                              )
                            : Icon(product.icon, color: _primary),
                        title: Text(product.name),
                        subtitle: Text(product.description),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (product.hasSizes)
                              Wrap(
                                spacing: 4,
                                runSpacing: 2,
                                children: product.sizes
                                    .map(
                                      (s) => Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: _primary.withValues(alpha: .12),
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                        ),
                                        child: Text(
                                          '${s.name} ${_fmtPrice(s.price)} ج.م',
                                          style: const TextStyle(
                                            fontSize: 13,
                                            color: _primary,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    )
                                    .toList(),
                              )
                            else
                              Text(
                                '${_fmtPrice(product.price)} ج.م${product.soldByWeight ? ' / كجم' : ''}',
                                style: const TextStyle(
                                  color: _primary,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                            const SizedBox(width: 12),
                            IconButton(
                              tooltip: 'تعديل المنتج',
                              onPressed: () async {
                                await _editProduct(product);
                                refresh?.call();
                              },
                              icon: const Icon(
                                Icons.edit_outlined,
                                color: _primary,
                              ),
                            ),
                            IconButton(
                              tooltip: 'حذف المنتج',
                              onPressed: () async {
                                await _deleteProduct(product);
                                refresh?.call();
                              },
                              icon: const Icon(
                                Icons.delete_outline,
                                color: _danger,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
      ),
    ],
  );

  Widget _buildCategories([VoidCallback? refresh]) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        alignment: WrapAlignment.end,
        spacing: 10,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: () => _exportCatalogToExcel(products: false),
            icon: const Icon(Icons.download_outlined),
            label: const Text('تنزيل شيت الأصناف'),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              await _importCatalogFromExcel();
              refresh?.call();
            },
            icon: const Icon(Icons.restore_page_outlined),
            label: const Text('استرداد من Excel'),
          ),
          FilledButton.icon(
            onPressed: () async {
              await _addCategory();
              refresh?.call();
            },
            icon: const Icon(Icons.add),
            label: const Text('إضافة صنف'),
          ),
        ],
      ),
      const SizedBox(height: 10),
      Expanded(
        child: _categories.isEmpty
            ? const Center(child: Text('لا توجد أصناف'))
            : ListView.separated(
                itemCount: _categories.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, index) {
                  final category = _categories[index];
                  final count = _products
                      .where((product) => product.category == category)
                      .length;
                  final hasImage = _categoryImages.containsKey(category);
                  return ListTile(
                    leading: GestureDetector(
                      onTap: () async {
                        final result = await fp.FilePicker.pickFiles(
                          type: fp.FileType.image,
                          withData: true,
                          lockParentWindow: true,
                        );
                        if (result == null || result.files.isEmpty) return;
                        final bytes =
                            result.files.first.bytes ??
                            (result.files.first.path != null
                                ? await File(
                                    result.files.first.path!,
                                  ).readAsBytes()
                                : null);
                        if (bytes == null || bytes.isEmpty) return;
                        final base64 = base64Encode(bytes);
                        setState(() {
                          _categoryImages[category] = base64;
                          _imageProviderCache.remove(category);
                        });
                        await widget.onCategoryImagesChanged(_categoryImages);
                      },
                      child: Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: _surfaceHigh,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: _outline),
                          image: hasImage
                              ? DecorationImage(
                                  image: _categoryImageProvider(category)!,
                                  fit: BoxFit.cover,
                                )
                              : null,
                        ),
                        child: hasImage
                            ? Align(
                                alignment: Alignment.bottomRight,
                                child: Container(
                                  padding: const EdgeInsets.all(2),
                                  decoration: BoxDecoration(
                                    color: _primary,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: const Icon(
                                    Icons.camera_alt,
                                    size: 12,
                                    color: Colors.white,
                                  ),
                                ),
                              )
                            : Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    _iconForCategory(category),
                                    color: _muted,
                                    size: 20,
                                  ),
                                  const Text(
                                    'صورة',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: _muted,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ),
                    title: Text(category),
                    subtitle: Text('$count منتج'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (hasImage)
                          IconButton(
                            tooltip: 'حذف الصورة',
                            onPressed: () async {
                              setState(() {
                                _categoryImages.remove(category);
                                _imageProviderCache.remove(category);
                              });
                              await widget.onCategoryImagesChanged(
                                _categoryImages,
                              );
                            },
                            icon: const Icon(
                              Icons.image_not_supported_outlined,
                              size: 18,
                              color: _danger,
                            ),
                          ),
                        IconButton(
                          tooltip: 'تعديل الصنف',
                          onPressed: () async {
                            await _editCategory(category);
                            refresh?.call();
                          },
                          icon: const Icon(
                            Icons.edit_outlined,
                            color: _primary,
                          ),
                        ),
                        IconButton(
                          tooltip: 'حذف الصنف',
                          onPressed: () async {
                            await _deleteCategory(category);
                            refresh?.call();
                          },
                          icon: const Icon(
                            Icons.delete_outline,
                            color: _danger,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
      ),
    ],
  );

  Future<void> _editAddOn([AddOn? existing]) async {
    final name = TextEditingController(text: existing?.name ?? '');
    final price = TextEditingController(
      text: existing?.price.toStringAsFixed(2) ?? '',
    );
    final result = await showDialog<AddOn>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(existing == null ? 'إضافة إضافة جديدة' : 'تعديل الإضافة'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'اسم الإضافة'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: price,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                ],
                decoration: const InputDecoration(
                  labelText: 'السعر',
                  suffixText: 'ج.م',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () {
              final value = double.tryParse(
                price.text.trim().replaceAll(',', '.'),
              );
              if (name.text.trim().isEmpty || value == null || value < 0)
                return;
              final id =
                  existing?.id ??
                  (_addOns.isEmpty
                      ? 1
                      : _addOns
                                .map((item) => item.id)
                                .reduce((a, b) => a > b ? a : b) +
                            1);
              Navigator.pop(context, AddOn(id, name.text.trim(), value));
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    name.dispose();
    price.dispose();
    if (result == null) return;
    setState(() {
      final index = _addOns.indexWhere((item) => item.id == result.id);
      if (index == -1) {
        _addOns.add(result);
      } else {
        _addOns[index] = result;
      }
    });
    await widget.onAddOnsChanged(_addOns);
  }

  Future<void> _exportAddOnsToExcel() async {
    try {
      final workbook = Excel.createExcel();
      final sheet = workbook['الإضافات'];
      workbook.delete('Sheet1');
      sheet.isRTL = true;
      sheet.appendRow([
        TextCellValue('رقم الإضافة'),
        TextCellValue('اسم الإضافة'),
        TextCellValue('السعر'),
      ]);
      for (final item in _addOns) {
        sheet.appendRow([
          IntCellValue(item.id),
          TextCellValue(item.name),
          DoubleCellValue(item.price),
        ]);
      }
      sheet.setColumnWidth(0, 16);
      sheet.setColumnWidth(1, 32);
      sheet.setColumnWidth(2, 18);
      final headerStyle = CellStyle(
        bold: true,
        fontColorHex: ExcelColor.white,
        backgroundColorHex: ExcelColor.fromHexString('#F58220'),
        horizontalAlign: HorizontalAlign.Center,
      );
      for (var column = 0; column < 3; column++) {
        sheet
                .cell(
                  CellIndex.indexByColumnRow(columnIndex: column, rowIndex: 0),
                )
                .cellStyle =
            headerStyle;
      }
      final encoded = workbook.encode();
      if (encoded == null) throw StateError('تعذر إنشاء ملف Excel');
      final date = DateFormat('yyyy-MM-dd', 'en').format(_appNow());
      final path = await fp.FilePicker.saveFile(
        dialogTitle: 'حفظ شيت الإضافات',
        fileName: 'RestoPOS-AddOns-$date.xlsx',
        type: fp.FileType.custom,
        allowedExtensions: const ['xlsx'],
        bytes: Uint8List.fromList(encoded),
        lockParentWindow: true,
      );
      if (path != null && mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم حفظ شيت الإضافات بنجاح')),
        );
    } catch (error) {
      if (mounted) await _showDataError('تعذر تصدير شيت الإضافات', error);
    }
  }

  Future<void> _importAddOnsFromExcel() async {
    final picked = await fp.FilePicker.pickFiles(
      type: fp.FileType.custom,
      allowedExtensions: const ['xlsx'],
      withData: true,
      lockParentWindow: true,
    );
    if (picked == null) return;
    try {
      final file = picked.files.single;
      final bytes =
          file.bytes ??
          (file.path == null ? null : await File(file.path!).readAsBytes());
      if (bytes == null) throw const FormatException('تعذر قراءة الملف');
      final workbook = Excel.decodeBytes(bytes);
      Sheet? sheet;
      int? nameColumn;
      int? priceColumn;
      for (final candidate in workbook.tables.values) {
        if (candidate.rows.isEmpty) continue;
        final headers = <String, int>{};
        for (var i = 0; i < candidate.rows.first.length; i++) {
          headers[_excelText(
                candidate.rows.first[i],
              ).toLowerCase().replaceAll(' ', '')] =
              i;
        }
        nameColumn =
            headers['اسمالإضافة'] ??
            headers['الإضافة'] ??
            headers['name'] ??
            headers['addon'];
        priceColumn = headers['السعر'] ?? headers['price'];
        if (nameColumn != null && priceColumn != null) {
          sheet = candidate;
          break;
        }
      }
      if (sheet == null || nameColumn == null || priceColumn == null)
        throw const FormatException('الأعمدة المطلوبة: اسم الإضافة، السعر');
      final imported = <AddOn>[];
      var skipped = 0;
      var nextId = _addOns.isEmpty
          ? 1
          : _addOns.map((item) => item.id).reduce((a, b) => a > b ? a : b) + 1;
      for (final row in sheet.rows.skip(1)) {
        final name = nameColumn < row.length ? _excelText(row[nameColumn]) : '';
        final priceText = priceColumn < row.length
            ? _excelText(row[priceColumn])
            : '';
        final price = double.tryParse(priceText.replaceAll(',', '.'));
        final duplicate =
            _addOns.any(
              (item) => item.name.toLowerCase() == name.toLowerCase(),
            ) ||
            imported.any(
              (item) => item.name.toLowerCase() == name.toLowerCase(),
            );
        if (name.isEmpty || price == null || price < 0 || duplicate) {
          skipped++;
          continue;
        }
        imported.add(AddOn(nextId++, name, price));
      }
      if (imported.isEmpty)
        throw const FormatException('لا توجد إضافات جديدة صالحة للاستيراد');
      setState(() => _addOns.addAll(imported));
      await widget.onAddOnsChanged(_addOns);
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'تم استيراد ${imported.length} إضافة${skipped > 0 ? ' وتجاهل $skipped صف مكرر أو غير صالح' : ''}',
            ),
          ),
        );
    } catch (error) {
      if (mounted) await _showDataError('تعذر استيراد شيت الإضافات', error);
    }
  }

  Future<void> _deleteAddOn(AddOn item) async {
    if (!await _confirmDelete('هل تريد حذف الإضافة «${item.name}»؟')) return;
    setState(() => _addOns.removeWhere((value) => value.id == item.id));
    await widget.onAddOnsChanged(_addOns);
  }

  Widget _buildAddOns() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        alignment: WrapAlignment.end,
        spacing: 10,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: _exportAddOnsToExcel,
            icon: const Icon(Icons.download_outlined),
            label: const Text('تنزيل شيت الإضافات'),
          ),
          OutlinedButton.icon(
            onPressed: _importAddOnsFromExcel,
            icon: const Icon(Icons.upload_file_outlined),
            label: const Text('استيراد من Excel'),
          ),
          FilledButton.icon(
            onPressed: () => _editAddOn(),
            icon: const Icon(Icons.add),
            label: const Text('إضافة جديدة'),
          ),
        ],
      ),
      const SizedBox(height: 10),
      Expanded(
        child: _addOns.isEmpty
            ? const Center(child: Text('لا توجد إضافات'))
            : ListView.separated(
                itemCount: _addOns.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, index) {
                  final item = _addOns[index];
                  return ListTile(
                    leading: const Icon(
                      Icons.add_circle_outline,
                      color: _primary,
                    ),
                    title: Text(item.name),
                    subtitle: Text('${item.price.toStringAsFixed(2)} ج.م'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          onPressed: () => _editAddOn(item),
                          icon: const Icon(
                            Icons.edit_outlined,
                            color: _primary,
                          ),
                        ),
                        IconButton(
                          onPressed: () => _deleteAddOn(item),
                          icon: const Icon(
                            Icons.delete_outline,
                            color: _danger,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
      ),
    ],
  );

  Future<void> _showProductsManagement() => showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, refreshDialog) => Dialog(
        backgroundColor: _surfaceLow,
        child: SizedBox(
          width: 760,
          height: 650,
          child: Padding(
            padding: const EdgeInsets.all(22),
            child: Column(
              children: [
                Row(
                  children: [
                    const Text(
                      'إدارة المنتجات',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const Divider(),
                Expanded(child: _buildProducts(() => refreshDialog(() {}))),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> _showCategoriesManagement() => showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, refreshDialog) => Dialog(
        backgroundColor: _surfaceLow,
        child: SizedBox(
          width: 650,
          height: 600,
          child: Padding(
            padding: const EdgeInsets.all(22),
            child: Column(
              children: [
                Row(
                  children: [
                    const Text(
                      'إدارة الأصناف',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const Divider(),
                Expanded(child: _buildCategories(() => refreshDialog(() {}))),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _buildDashboardPage(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: _surfaceLow,
        title: const Text('نظرة عامة على المطعم'),
        actions: [
          TextButton.icon(
            onPressed: _showCategoriesManagement,
            icon: const Icon(Icons.category_outlined),
            label: const Text('الأصناف'),
          ),
          TextButton.icon(
            onPressed: _showProductsManagement,
            icon: const Icon(Icons.inventory_2_outlined),
            label: const Text('المنتجات'),
          ),
          IconButton(
            tooltip: 'تحديث البيانات',
            onPressed: _loadOrders,
            icon: const Icon(Icons.refresh),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _AdminCard(
                          icon: Icons.person,
                          label: 'الكاشير',
                          value: widget.cashierName,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: _AdminCard(
                          icon: Icons.timer_outlined,
                          label: 'مدة الشيفت',
                          value: _duration,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: _AdminCard(
                          icon: Icons.receipt_long,
                          label: 'عدد الطلبات',
                          value: '${_orders.length}',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: _AdminCard(
                          icon: Icons.account_balance_wallet_outlined,
                          label: 'رصيد البداية',
                          value:
                              '${widget.openingBalance.toStringAsFixed(2)} ج.م',
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: _AdminCard(
                          icon: Icons.trending_up,
                          label: 'مبيعات الشيفت',
                          value: '${_sales.toStringAsFixed(2)} ج.م',
                          accent: true,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: _AdminCard(
                          icon: Icons.payments_outlined,
                          label: 'الرصيد المتوقع',
                          value:
                              '${(widget.openingBalance + _sales).toStringAsFixed(2)} ج.م',
                          accent: true,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  const Text(
                    'طلبات الشيفت',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: _orders.isEmpty
                        ? const Center(
                            child: Text(
                              'لم يتم تسجيل طلبات في هذا الشيفت حتى الآن',
                              style: TextStyle(color: _muted),
                            ),
                          )
                        : ListView.separated(
                            itemCount: _orders.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 8),
                            itemBuilder: (_, index) {
                              final order = _orders[index];
                              final createdAt = DateTime.parse(
                                order['createdAt'] as String,
                              );
                              final items = order['items'] as List<dynamic>;
                              return ListTile(
                                tileColor: _surfaceHigh,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                leading: CircleAvatar(
                                  backgroundColor: _primaryContainer,
                                  foregroundColor: const Color(0xFF1A1F26),
                                  child: Text('${items.length}'),
                                ),
                                title: Text(
                                  'طلب #${order['number']} — ${order['type']}',
                                ),
                                subtitle: Text(
                                  DateFormat(
                                    'yyyy/MM/dd - hh:mm:ss a',
                                    'en',
                                  ).format(createdAt),
                                ),
                                trailing: Text(
                                  '${(order['total'] as num).toStringAsFixed(2)} ج.م',
                                  style: const TextStyle(
                                    color: _primary,
                                    fontSize: 17,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
    );
  }

  Future<bool?> _editAdminOrder(Map<String, dynamic> order) async {
    final nameCtrl = TextEditingController(
      text: order['customerName'] as String? ?? '',
    );
    final phoneCtrl = TextEditingController(
      text: order['customerPhone'] as String? ?? '',
    );
    final addressCtrl = TextEditingController(
      text: order['customerAddress'] as String? ?? '',
    );
    final areaCtrl = TextEditingController(
      text: order['customerArea'] as String? ?? '',
    );
    final noteCtrl = TextEditingController(
      text: order['note'] as String? ?? '',
    );
    final deliveryFeeCtrl = TextEditingController(
      text: ((order['deliveryFee'] as num?)?.toDouble() ?? 0).toStringAsFixed(
        2,
      ),
    );
    String type = order['type'] as String;
    List<dynamic> items = List<Map<String, dynamic>>.from(
      (order['items'] as List<dynamic>?)?.map(
            (e) => Map<String, dynamic>.from(e as Map),
          ) ??
          [],
    );
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          backgroundColor: _surfaceHigh,
          title: Text(
            'تعديل الطلب #${order['number']}',
            style: const TextStyle(fontSize: 18),
          ),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<String>(
                    value: type,
                    decoration: const InputDecoration(
                      labelText: 'نوع الطلب',
                      isDense: true,
                    ),
                    items: ['صالة', 'توصيل', 'استلام']
                        .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                        .toList(),
                    onChanged: (v) => refresh(() => type = v ?? type),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'اسم العميل',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: phoneCtrl,
                    decoration: const InputDecoration(
                      labelText: 'رقم الهاتف',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: addressCtrl,
                    decoration: const InputDecoration(
                      labelText: 'العنوان',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: areaCtrl,
                    decoration: const InputDecoration(
                      labelText: 'المنطقة',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: deliveryFeeCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'رسوم التوصيل',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(
                      labelText: 'ملاحظة',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Divider(),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Text(
                        'العناصر',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(
                          Icons.add_circle_outline,
                          color: _primary,
                        ),
                        tooltip: 'إضافة صنف',
                        onPressed: () async {
                          final selected =
                              await showDialog<Map<String, dynamic>>(
                                context: ctx,
                                builder: (pickerCtx) =>
                                    _ProductPickerDialog(products: _products),
                              );
                          if (selected != null)
                            refresh(() => items.add(selected));
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ...items.asMap().entries.map((entry) {
                    final i = entry.key;
                    final item = entry.value;
                    final qty = (item['quantity'] as num?)?.toInt() ?? 1;
                    final price = (item['price'] as num?)?.toDouble() ?? 0;
                    final name = item['name'] as String? ?? '';
                    final size = item['size'] as String?;
                    return Card(
                      margin: const EdgeInsets.only(bottom: 4),
                      child: ListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                        ),
                        title: Text(name, style: const TextStyle(fontSize: 13)),
                        subtitle: Text(
                          '${_fmtPrice(price)} ج.م × $qty${size != null ? ' ($size)' : ''}',
                          style: const TextStyle(fontSize: 12),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(
                                Icons.remove_circle_outline,
                                size: 18,
                              ),
                              onPressed: () => refresh(() {
                                if (qty > 1) {
                                  items[i] = Map<String, dynamic>.from(item)
                                    ..['quantity'] = qty - 1;
                                } else {
                                  items.removeAt(i);
                                }
                              }),
                            ),
                            Text(
                              '$qty',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.add_circle_outline,
                                size: 18,
                              ),
                              onPressed: () => refresh(() {
                                items[i] = Map<String, dynamic>.from(item)
                                  ..['quantity'] = qty + 1;
                              }),
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.delete_outline,
                                size: 18,
                                color: _danger,
                              ),
                              onPressed: () => refresh(() => items.removeAt(i)),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton.icon(
              onPressed: () {
                final deliveryFee =
                    double.tryParse(deliveryFeeCtrl.text.trim()) ?? 0;
                final subtotal = items.fold<double>(
                  0,
                  (sum, i) =>
                      sum +
                      ((i['price'] as num?)?.toDouble() ?? 0) *
                          ((i['quantity'] as num?)?.toDouble() ?? 1),
                );
                order['type'] = type;
                order['customerName'] = nameCtrl.text.trim();
                order['customerPhone'] = phoneCtrl.text.trim();
                order['customerAddress'] = addressCtrl.text.trim();
                order['customerArea'] = areaCtrl.text.trim();
                order['note'] = noteCtrl.text.trim();
                order['deliveryFee'] = deliveryFee;
                order['items'] = items;
                // Keep the saved dine-in service charge; other types have none.
                final serviceFee = type == OrderType.dineIn.label
                    ? ((order['serviceFee'] as num?)?.toDouble() ?? 0)
                    : 0.0;
                order['serviceFee'] = serviceFee;
                order['total'] = subtotal + serviceFee + deliveryFee;
                Navigator.pop(ctx, true);
              },
              icon: const Icon(Icons.save),
              label: const Text('حفظ التعديلات'),
            ),
          ],
        ),
      ),
    );
    if (result == true) {
      final prefs = await AppDb.getInstance();
      await prefs.saveOrder(order);
      await _loadOrders();
    }
    nameCtrl.dispose();
    phoneCtrl.dispose();
    addressCtrl.dispose();
    areaCtrl.dispose();
    noteCtrl.dispose();
    deliveryFeeCtrl.dispose();
    return result;
  }

  Widget _buildOrdersPage() {
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final order in _allOrders) {
      final shiftKey = order['shiftStartedAt'] as String? ?? 'legacy';
      grouped.putIfAbsent(shiftKey, () => []).add(order);
    }
    final groups = grouped.entries.toList()
      ..sort((a, b) {
        if (a.key == 'legacy') return 1;
        if (b.key == 'legacy') return -1;
        return b.key.compareTo(a.key);
      });
    final allSales = _allOrders.fold<double>(
      0,
      (sum, order) => sum + (order['total'] as num).toDouble(),
    );
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'الطلبات حسب الشيفتات',
            style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          Text(
            '${_allOrders.length} طلب • مبيعات ${allSales.toStringAsFixed(2)} ج.م • ${groups.length} شيفت',
            style: const TextStyle(color: _muted),
          ),
          const SizedBox(height: 18),
          Expanded(
            child: groups.isEmpty
                ? const Center(child: Text('لا توجد طلبات مسجلة'))
                : ListView.separated(
                    itemCount: groups.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (_, index) {
                      final group = groups[index];
                      final orders = group.value
                        ..sort(
                          (a, b) => (b['createdAt'] as String).compareTo(
                            a['createdAt'] as String,
                          ),
                        );
                      final started = group.key == 'legacy'
                          ? null
                          : DateTime.tryParse(group.key);
                      final total = orders.fold<double>(
                        0,
                        (sum, order) =>
                            sum + (order['total'] as num).toDouble(),
                      );
                      final cashier =
                          orders.first['cashier'] as String? ?? 'غير محدد';
                      return Card(
                        margin: EdgeInsets.zero,
                        clipBehavior: Clip.antiAlias,
                        child: ExpansionTile(
                          initiallyExpanded: index == 0,
                          leading: const CircleAvatar(
                            backgroundColor: _surfaceHighest,
                            child: Icon(Icons.schedule, color: _primary),
                          ),
                          title: Text(
                            started == null
                                ? 'طلبات قديمة بدون شيفت'
                                : 'شيفت ${DateFormat('yyyy/MM/dd - hh:mm a', 'en').format(started)}',
                          ),
                          subtitle: Text(
                            '$cashier • ${orders.length} طلب • ${total.toStringAsFixed(2)} ج.م',
                          ),
                          children: orders.map((order) {
                            final items = order['items'] as List<dynamic>;
                            final createdAt = DateTime.parse(
                              order['createdAt'] as String,
                            );
                            final itemSummary = items
                                .map((i) {
                                  final q =
                                      (i['quantity'] as num?)?.toDouble() ?? 1;
                                  final qty = q == q.roundToDouble()
                                      ? q.toInt().toString()
                                      : q.toString();
                                  return '${i['name']} ×$qty';
                                })
                                .join('، ');
                            return ListTile(
                              tileColor: _surfaceHigh,
                              leading: _OrderNumberBadge(
                                number: order['number'],
                              ),
                              title: Text(
                                '${order['type']} • ${items.length} عناصر • ${DateFormat('hh:mm a', 'en').format(createdAt)}',
                              ),
                              subtitle: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 400,
                                ),
                                child: Text(
                                  itemSummary,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: _muted,
                                  ),
                                ),
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '${(order['total'] as num).toStringAsFixed(2)} ج.م',
                                    style: const TextStyle(
                                      color: _primary,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 16,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  IconButton(
                                    icon: const Icon(
                                      Icons.edit_outlined,
                                      size: 18,
                                      color: _primary,
                                    ),
                                    tooltip: 'تعديل الطلب',
                                    onPressed: () async {
                                      final updated = await _editAdminOrder(
                                        order,
                                      );
                                      if (updated == true && mounted)
                                        setState(() {});
                                    },
                                  ),
                                  IconButton(
                                    icon: const Icon(
                                      Icons.delete_outline,
                                      size: 18,
                                      color: _danger,
                                    ),
                                    tooltip: 'إلغاء الطلب',
                                    onPressed: () async {
                                      final confirm = await showDialog<bool>(
                                        context: context,
                                        builder: (ctx) => AlertDialog(
                                          title: const Text('إلغاء الطلب'),
                                          content: Text(
                                            'هل تريد إلغاء الطلب #${order['number']}؟',
                                          ),
                                          actions: [
                                            TextButton(
                                              onPressed: () =>
                                                  Navigator.pop(ctx, false),
                                              child: const Text('لا'),
                                            ),
                                            FilledButton(
                                              style: FilledButton.styleFrom(
                                                backgroundColor: _danger,
                                              ),
                                              onPressed: () =>
                                                  Navigator.pop(ctx, true),
                                              child: const Text('نعم، إلغاء'),
                                            ),
                                          ],
                                        ),
                                      );
                                      if (confirm == true) {
                                        final prefs =
                                            await AppDb.getInstance();
                                        await prefs.deleteOrder(
                                          (order['number'] as num).toInt(),
                                          order['createdAt'] as String,
                                        );
                                        await _loadOrders();
                                        if (mounted) setState(() {});
                                      }
                                    },
                                  ),
                                ],
                              ),
                            );
                          }).toList(),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildShiftsPage() => Padding(
    padding: const EdgeInsets.all(24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'سجل الشيفتات',
          style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        const Text(
          'كل الشيفتات المغلقة محفوظة محليًا على هذا الجهاز',
          style: TextStyle(color: _muted),
        ),
        const SizedBox(height: 18),
        Expanded(
          child: _shifts.isEmpty
              ? const Center(child: Text('لا توجد شيفتات مغلقة بعد'))
              : ListView.separated(
                  itemCount: _shifts.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, index) {
                    final shift = _shifts[index];
                    final started = DateTime.parse(
                      shift['startedAt'] as String,
                    );
                    final closed = DateTime.parse(shift['closedAt'] as String);
                    return ListTile(
                      tileColor: _surfaceHigh,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      leading: const CircleAvatar(
                        backgroundColor: _surfaceHighest,
                        child: Icon(Icons.schedule, color: _primary),
                      ),
                      title: Text(
                        '${shift['cashier']} • ${DateFormat('yyyy/MM/dd', 'en').format(started)}',
                      ),
                      subtitle: Text(
                        '${DateFormat('hh:mm a', 'en').format(started)} - ${DateFormat('hh:mm a', 'en').format(closed)} • ${shift['ordersCount']} طلب',
                      ),
                      trailing: Text(
                        '${(shift['sales'] as num).toStringAsFixed(2)} ج.م',
                        style: const TextStyle(
                          color: _primary,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    ),
  );

  double get _expensesTotal => _expenses.fold(
    0,
    (sum, expense) => sum + (expense['amount'] as num).toDouble(),
  );

  Future<void> _addExpense() async {
    final title = TextEditingController();
    final amount = TextEditingController();
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('إضافة مصروف'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: title,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'بيان المصروف'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: amount,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
              ],
              decoration: const InputDecoration(
                labelText: 'المبلغ',
                suffixText: 'ج.م',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () {
              final value = double.tryParse(amount.text.replaceAll(',', '.'));
              if (title.text.trim().isEmpty || value == null || value <= 0)
                return;
              Navigator.pop(context, {
                'title': title.text.trim(),
                'amount': value,
                'createdAt': _appNow().toIso8601String(),
              });
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    title.dispose();
    amount.dispose();
    if (result == null) return;
    _expenses.insert(0, result);
    final prefs = await AppDb.getInstance();
    await prefs.setStringList(
      'restaurant_expenses',
      _expenses.map(jsonEncode).toList(),
    );
    if (mounted) setState(() {});
  }

  Future<void> _deleteExpense(int index) async {
    if (!await _confirmDelete('هل تريد حذف هذا المصروف؟')) return;
    setState(() => _expenses.removeAt(index));
    final prefs = await AppDb.getInstance();
    await prefs.setStringList(
      'restaurant_expenses',
      _expenses.map(jsonEncode).toList(),
    );
  }

  Future<void> _addCustomer() async {
    final phoneCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    String? error;
    List<CustomerAddress> addresses = [];
    String? pendingArea;
    final pendingAddrCtrl = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          backgroundColor: _surfaceHigh,
          title: const Text('إضافة عميل جديد'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: phoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'رقم الهاتف',
                    prefixIcon: Icon(Icons.phone),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'اسم العميل',
                    prefixIcon: Icon(Icons.person),
                  ),
                ),
                const SizedBox(height: 14),
                const Divider(),
                const SizedBox(height: 6),
                DropdownButtonFormField<String>(
                  value: pendingArea,
                  decoration: const InputDecoration(
                    labelText: 'المنطقة',
                    prefixIcon: Icon(Icons.location_on_outlined),
                  ),
                  items: _areas
                      .map(
                        (a) => DropdownMenuItem(
                          value: a.name,
                          child: Text(a.name),
                        ),
                      )
                      .toList(),
                  onChanged: (v) => refresh(() => pendingArea = v),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: pendingAddrCtrl,
                        decoration: const InputDecoration(labelText: 'العنوان'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      onPressed: () {
                        if (pendingArea == null || pendingArea!.isEmpty) {
                          refresh(() => error = 'اختر المنطقة أولاً');
                          return;
                        }
                        if (pendingAddrCtrl.text.trim().isEmpty) {
                          refresh(() => error = 'أدخل العنوان');
                          return;
                        }
                        final dup = addresses.any(
                          (a) =>
                              a.name == pendingAddrCtrl.text.trim() &&
                              a.area == pendingArea,
                        );
                        if (dup) {
                          refresh(
                            () =>
                                error = 'هذا العنوان موجود بالفعل لهذه المنطقة',
                          );
                          return;
                        }
                        refresh(() {
                          addresses.add(
                            CustomerAddress(
                              name: pendingAddrCtrl.text.trim(),
                              area: pendingArea!,
                            ),
                          );
                          pendingAddrCtrl.clear();
                          error = null;
                        });
                      },
                      child: const Icon(Icons.add),
                    ),
                  ],
                ),
                if (addresses.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ...addresses.map(
                    (a) => ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(a.name, style: const TextStyle(fontSize: 13)),
                      subtitle: Text(
                        a.area,
                        style: const TextStyle(fontSize: 12, color: _muted),
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.close, size: 18, color: _danger),
                        onPressed: () => refresh(() => addresses.remove(a)),
                      ),
                    ),
                  ),
                ],
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(error!, style: const TextStyle(color: _danger)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                if (phoneCtrl.text.trim().isEmpty) {
                  refresh(() => error = 'رقم الهاتف مطلوب');
                  return;
                }
                if (nameCtrl.text.trim().isEmpty) {
                  refresh(() => error = 'اسم العميل مطلوب');
                  return;
                }
                final dup = _customers.any(
                  (c) =>
                      _normalizeAdminPhone(c.phone) ==
                      _normalizeAdminPhone(phoneCtrl.text.trim()),
                );
                if (dup) {
                  refresh(() => error = 'يوجد عميل بنفس رقم الهاتف');
                  return;
                }
                Navigator.pop(context, true);
              },
              child: const Text('إضافة'),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      final customer = Customer(
        phone: phoneCtrl.text.trim(),
        name: nameCtrl.text.trim(),
        addresses: addresses,
      );
      setState(() => _customers.insert(0, customer));
      await _saveCustomersList();
    }
    phoneCtrl.dispose();
    nameCtrl.dispose();
    pendingAddrCtrl.dispose();
  }

  String _normalizeAdminPhone(String value) =>
      value.replaceAll(RegExp(r'[^0-9+]'), '');

  Future<void> _editCustomer(Customer customer) async {
    final phoneCtrl = TextEditingController(text: customer.phone);
    final nameCtrl = TextEditingController(text: customer.name);
    String? error;
    List<CustomerAddress> addresses = List<CustomerAddress>.from(
      customer.addresses,
    );
    String? pendingArea;
    final pendingAddrCtrl = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          backgroundColor: _surfaceHigh,
          title: const Text('تعديل بيانات العميل'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: phoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'رقم الهاتف',
                    prefixIcon: Icon(Icons.phone),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'اسم العميل',
                    prefixIcon: Icon(Icons.person),
                  ),
                ),
                const SizedBox(height: 14),
                const Divider(),
                const SizedBox(height: 6),
                DropdownButtonFormField<String>(
                  value: pendingArea,
                  decoration: const InputDecoration(
                    labelText: 'إضافة عنوان جديد — المنطقة',
                    prefixIcon: Icon(Icons.location_on_outlined),
                  ),
                  items: _areas
                      .map(
                        (a) => DropdownMenuItem(
                          value: a.name,
                          child: Text(a.name),
                        ),
                      )
                      .toList(),
                  onChanged: (v) => refresh(() => pendingArea = v),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: pendingAddrCtrl,
                        decoration: const InputDecoration(labelText: 'العنوان'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      onPressed: () {
                        if (pendingArea == null || pendingArea!.isEmpty) {
                          refresh(() => error = 'اختر المنطقة أولاً');
                          return;
                        }
                        if (pendingAddrCtrl.text.trim().isEmpty) {
                          refresh(() => error = 'أدخل العنوان');
                          return;
                        }
                        final dup = addresses.any(
                          (a) =>
                              a.name == pendingAddrCtrl.text.trim() &&
                              a.area == pendingArea,
                        );
                        if (dup) {
                          refresh(
                            () =>
                                error = 'هذا العنوان موجود بالفعل لهذه المنطقة',
                          );
                          return;
                        }
                        refresh(() {
                          addresses.add(
                            CustomerAddress(
                              name: pendingAddrCtrl.text.trim(),
                              area: pendingArea!,
                            ),
                          );
                          pendingAddrCtrl.clear();
                          error = null;
                        });
                      },
                      child: const Icon(Icons.add),
                    ),
                  ],
                ),
                if (addresses.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ...addresses.map(
                    (a) => ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(a.name, style: const TextStyle(fontSize: 13)),
                      subtitle: Text(
                        a.area,
                        style: const TextStyle(fontSize: 12, color: _muted),
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.close, size: 18, color: _danger),
                        onPressed: () => refresh(() => addresses.remove(a)),
                      ),
                    ),
                  ),
                ],
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(error!, style: const TextStyle(color: _danger)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                if (phoneCtrl.text.trim().isEmpty) {
                  refresh(() => error = 'رقم الهاتف مطلوب');
                  return;
                }
                if (nameCtrl.text.trim().isEmpty) {
                  refresh(() => error = 'اسم العميل مطلوب');
                  return;
                }
                Navigator.pop(context, true);
              },
              child: const Text('حفظ التعديلات'),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      final updated = Customer(
        phone: phoneCtrl.text.trim(),
        name: nameCtrl.text.trim(),
        addresses: addresses,
      );
      setState(() {
        final index = _customers.indexWhere(
          (c) =>
              _normalizeAdminPhone(c.phone) ==
              _normalizeAdminPhone(customer.phone),
        );
        if (index != -1) _customers[index] = updated;
      });
      await _saveCustomersList();
    }
    phoneCtrl.dispose();
    nameCtrl.dispose();
    pendingAddrCtrl.dispose();
  }

  Future<void> _deleteCustomer(Customer customer) async {
    if (!await _confirmDelete('هل تريد حذف العميل «${customer.name}»؟')) return;
    setState(
      () => _customers.removeWhere(
        (c) =>
            _normalizeAdminPhone(c.phone) ==
            _normalizeAdminPhone(customer.phone),
      ),
    );
    await _saveCustomersList();
  }

  Future<void> _saveCustomersList() async {
    final prefs = await AppDb.getInstance();
    await prefs.replaceAllCustomers(
      _customers.map((c) => c.toJson()).toList(),
    );
  }

  Widget _buildCustomersPage() => Padding(
    padding: const EdgeInsets.all(24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'العملاء',
                    style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
                  ),
                  Text(
                    'إدارة بيانات العملاء وأرقام الهواتف',
                    style: TextStyle(color: _muted),
                  ),
                ],
              ),
            ),
            FilledButton.icon(
              onPressed: _addCustomer,
              icon: const Icon(Icons.add),
              label: const Text('إضافة عميل'),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Expanded(
          child: _customers.isEmpty
              ? const Center(
                  child: Text(
                    'لا يوجد عملاء مسجلين',
                    style: TextStyle(color: _muted),
                  ),
                )
              : ListView.separated(
                  itemCount: _customers.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, index) {
                    final customer = _customers[index];
                    return ListTile(
                      leading: CircleAvatar(
                        backgroundColor: _primary.withValues(alpha: .14),
                        child: Text(
                          customer.name.isNotEmpty ? customer.name[0] : '?',
                          style: const TextStyle(
                            color: _primary,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      title: Text(customer.name),
                      subtitle: Text(
                        customer.addresses.isEmpty
                            ? customer.phone
                            : '${customer.phone} — ${customer.addresses.map((a) => '${a.name} (${a.area})').join(', ')}',
                        style: const TextStyle(fontSize: 12),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'تعديل',
                            onPressed: () => _editCustomer(customer),
                            icon: const Icon(
                              Icons.edit_outlined,
                              color: _primary,
                            ),
                          ),
                          IconButton(
                            tooltip: 'حذف',
                            onPressed: () => _deleteCustomer(customer),
                            icon: const Icon(
                              Icons.delete_outline,
                              color: _danger,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    ),
  );

  Future<void> _addArea() async {
    final nameCtrl = TextEditingController();
    final feeCtrl = TextEditingController();
    String? error;
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          backgroundColor: _surfaceHigh,
          title: const Text('إضافة منطقة جديدة'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'اسم المنطقة',
                    prefixIcon: Icon(Icons.location_on_outlined),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: feeCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'سعر التوصيل (ج.م)',
                    prefixIcon: Icon(Icons.monetization_on_outlined),
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 10),
                  Text(error!, style: const TextStyle(color: _danger)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                if (nameCtrl.text.trim().isEmpty) {
                  refresh(() => error = 'اسم المنطقة مطلوب');
                  return;
                }
                final fee = double.tryParse(feeCtrl.text.trim());
                if (fee == null || fee < 0) {
                  refresh(() => error = 'أدخل سعر توصيل صحيح');
                  return;
                }
                final dup = _areas.any(
                  (a) =>
                      a.name.toLowerCase() ==
                      nameCtrl.text.trim().toLowerCase(),
                );
                if (dup) {
                  refresh(() => error = 'يوجد منطقة بنفس الاسم');
                  return;
                }
                Navigator.pop(context, true);
              },
              child: const Text('إضافة'),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      final fee = double.tryParse(feeCtrl.text.trim()) ?? 0;
      final area = DeliveryArea(name: nameCtrl.text.trim(), fee: fee);
      setState(() => _areas.add(area));
      await _saveAreasList();
    }
    nameCtrl.dispose();
    feeCtrl.dispose();
  }

  Future<void> _editArea(DeliveryArea area) async {
    final nameCtrl = TextEditingController(text: area.name);
    final feeCtrl = TextEditingController(
      text: area.fee.toStringAsFixed(
        area.fee == area.fee.roundToDouble() ? 0 : 2,
      ),
    );
    String? error;
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          backgroundColor: _surfaceHigh,
          title: const Text('تعديل المنطقة'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'اسم المنطقة',
                    prefixIcon: Icon(Icons.location_on_outlined),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: feeCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'سعر التوصيل (ج.م)',
                    prefixIcon: Icon(Icons.monetization_on_outlined),
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 10),
                  Text(error!, style: const TextStyle(color: _danger)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                if (nameCtrl.text.trim().isEmpty) {
                  refresh(() => error = 'اسم المنطقة مطلوب');
                  return;
                }
                final fee = double.tryParse(feeCtrl.text.trim());
                if (fee == null || fee < 0) {
                  refresh(() => error = 'أدخل سعر توصيل صحيح');
                  return;
                }
                Navigator.pop(context, true);
              },
              child: const Text('حفظ التعديلات'),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      final fee = double.tryParse(feeCtrl.text.trim()) ?? 0;
      final updated = DeliveryArea(name: nameCtrl.text.trim(), fee: fee);
      setState(() {
        final index = _areas.indexWhere((a) => a.name == area.name);
        if (index != -1) _areas[index] = updated;
      });
      await _saveAreasList();
    }
    nameCtrl.dispose();
    feeCtrl.dispose();
  }

  Future<void> _deleteArea(DeliveryArea area) async {
    if (!await _confirmDelete('هل تريد حذف المنطقة «${area.name}»؟')) return;
    setState(() => _areas.removeWhere((a) => a.name == area.name));
    await _saveAreasList();
  }

  Future<void> _saveAreasList() async {
    final prefs = await AppDb.getInstance();
    await prefs.replaceAllDeliveryAreas(
      _areas.map((a) => a.toJson()).toList(),
    );
  }

  Widget _buildAreasPage() => Padding(
    padding: const EdgeInsets.all(24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'مناطق التوصيل',
                    style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
                  ),
                  Text(
                    'إدارة مناطق التوصيل وأسعارها',
                    style: TextStyle(color: _muted),
                  ),
                ],
              ),
            ),
            FilledButton.icon(
              onPressed: _addArea,
              icon: const Icon(Icons.add),
              label: const Text('إضافة منطقة'),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Expanded(
          child: _areas.isEmpty
              ? const Center(
                  child: Text(
                    'لا توجد مناطق توصيل',
                    style: TextStyle(color: _muted),
                  ),
                )
              : ListView.separated(
                  itemCount: _areas.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, index) {
                    final area = _areas[index];
                    return ListTile(
                      leading: CircleAvatar(
                        backgroundColor: _primary.withValues(alpha: .14),
                        child: const Icon(
                          Icons.location_on_outlined,
                          color: _primary,
                        ),
                      ),
                      title: Text(area.name),
                      subtitle: Text(
                        'سعر التوصيل: ${_fmtPrice(area.fee)} ج.م',
                        style: const TextStyle(fontSize: 12),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'تعديل',
                            onPressed: () => _editArea(area),
                            icon: const Icon(
                              Icons.edit_outlined,
                              color: _primary,
                            ),
                          ),
                          IconButton(
                            tooltip: 'حذف',
                            onPressed: () => _deleteArea(area),
                            icon: const Icon(
                              Icons.delete_outline,
                              color: _danger,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    ),
  );

  Widget _buildExpensesPage() => Padding(
    padding: const EdgeInsets.all(24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'مصروفات المطعم',
                    style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
                  ),
                  Text(
                    'تسجيل المصروفات التشغيلية محليًا',
                    style: TextStyle(color: _muted),
                  ),
                ],
              ),
            ),
            FilledButton.icon(
              onPressed: _addExpense,
              icon: const Icon(Icons.add),
              label: const Text('إضافة مصروف'),
            ),
          ],
        ),
        const SizedBox(height: 18),
        _AdminCard(
          icon: Icons.payments_outlined,
          label: 'إجمالي المصروفات',
          value: '${_expensesTotal.toStringAsFixed(2)} ج.م',
        ),
        const SizedBox(height: 16),
        Expanded(
          child: _expenses.isEmpty
              ? const Center(child: Text('لا توجد مصروفات مسجلة'))
              : ListView.separated(
                  itemCount: _expenses.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, index) {
                    final expense = _expenses[index];
                    return ListTile(
                      leading: const Icon(
                        Icons.money_off_csred_outlined,
                        color: _danger,
                      ),
                      title: Text(expense['title'] as String),
                      subtitle: Text(
                        DateFormat('yyyy/MM/dd - hh:mm a', 'en').format(
                          DateTime.parse(expense['createdAt'] as String),
                        ),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${(expense['amount'] as num).toStringAsFixed(2)} ج.م',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          IconButton(
                            onPressed: () => _deleteExpense(index),
                            icon: const Icon(
                              Icons.delete_outline,
                              color: _danger,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    ),
  );

  Widget _buildReportsPage() {
    final typeTotals = <String, double>{};
    final productCounts = <String, double>{};
    final weightedProducts = <String>{};
    for (final order in _orders) {
      final type = order['type'] as String;
      typeTotals[type] =
          (typeTotals[type] ?? 0) + (order['total'] as num).toDouble();
      for (final rawItem in order['items'] as List<dynamic>) {
        final item = rawItem as Map<String, dynamic>;
        final name = item['name'] as String;
        productCounts[name] =
            (productCounts[name] ?? 0) + (item['quantity'] as num).toDouble();
        if (item['soldByWeight'] == true) weightedProducts.add(name);
      }
    }
    final topProducts = productCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text(
          'تقارير المطعم',
          style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        const Text(
          'ملخص أداء الشيفت الحالي حسب نوع الطلب والمنتجات',
          style: TextStyle(color: _muted),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(
              child: _AdminCard(
                icon: Icons.payments_rounded,
                label: 'إجمالي المبيعات',
                value: '${_sales.toStringAsFixed(2)} ج.م',
                accent: true,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: _AdminCard(
                icon: Icons.money_off_csred_outlined,
                label: 'المصروفات',
                value: '${_expensesTotal.toStringAsFixed(2)} ج.م',
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: _AdminCard(
                icon: Icons.account_balance_wallet_outlined,
                label: 'صافي التشغيل',
                value: '${(_sales - _expensesTotal).toStringAsFixed(2)} ج.م',
                accent: true,
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _ReportPanel(
                title: 'المبيعات حسب نوع الطلب',
                children: typeTotals.entries
                    .map(
                      (entry) => _ReportLine(
                        label: entry.key,
                        value: '${entry.value.toStringAsFixed(2)} ج.م',
                      ),
                    )
                    .toList(),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: _ReportPanel(
                title: 'الأكثر طلبًا',
                children: topProducts
                    .take(8)
                    .map(
                      (entry) => _ReportLine(
                        label: entry.key,
                        value: weightedProducts.contains(entry.key)
                            ? '${entry.value.toStringAsFixed(3)} كجم'
                            : '${entry.value.toStringAsFixed(0)} قطعة',
                      ),
                    )
                    .toList(),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _changeAdminPin() async {
    final first = TextEditingController();
    final second = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('تغيير PIN الإدارة'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: first,
              obscureText: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(labelText: 'PIN الجديد'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: second,
              obscureText: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(labelText: 'تأكيد PIN'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () {
              if (first.text.length >= 4 && first.text == second.text)
                Navigator.pop(context, first.text);
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    first.dispose();
    second.dispose();
    if (result == null) return;
    final prefs = await AppDb.getInstance();
    await prefs.setString('admin_pin', result);
    if (mounted)
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('تم تغيير PIN الإدارة')));
  }

  // Kept for backward UI compatibility; the settings are now edited inline.
  // ignore: unused_element
  Future<void> _editRestaurantSettings() async {
    final name = TextEditingController(text: _restaurantName);
    final address = TextEditingController(text: _restaurantAddress);
    final phones = TextEditingController(text: _restaurantPhones);
    final commercial = TextEditingController(text: _commercialRegister);
    final tax = TextEditingController(text: _taxNumber);
    var selectedDateTime = _appNow();
    var logoBase64 = _restaurantLogoBase64;
    final saved =
        await showDialog<bool>(
          context: context,
          builder: (context) => StatefulBuilder(
            builder: (context, refresh) => AlertDialog(
              scrollable: true,
              title: const Text('بيانات المطعم والبرنامج'),
              content: SizedBox(
                width: 620,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    InkWell(
                      onTap: () async {
                        final picked = await fp.FilePicker.pickFiles(
                          type: fp.FileType.image,
                          withData: true,
                        );
                        final bytes = picked?.files.single.bytes;
                        if (bytes != null)
                          refresh(() => logoBase64 = base64Encode(bytes));
                      },
                      child: Container(
                        width: 110,
                        height: 110,
                        decoration: BoxDecoration(
                          color: _surfaceHigh,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: _outline),
                        ),
                        child: _decodeMemoryImage(logoBase64) == null
                            ? const Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.add_photo_alternate_outlined,
                                    color: _primary,
                                  ),
                                  SizedBox(height: 4),
                                  Text(
                                    'اختيار اللوجو',
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ],
                              )
                            : ClipRRect(
                                borderRadius: BorderRadius.circular(19),
                                child: Image(
                                  image: _decodeMemoryImage(logoBase64)!,
                                  fit: BoxFit.cover,
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: name,
                      decoration: const InputDecoration(
                        labelText: 'اسم المطعم',
                        prefixIcon: Icon(Icons.restaurant),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: address,
                      decoration: const InputDecoration(
                        labelText: 'العنوان',
                        prefixIcon: Icon(Icons.location_on_outlined),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: phones,
                      decoration: const InputDecoration(
                        labelText: 'أرقام الهاتف',
                        hintText: '010... / 011...',
                        prefixIcon: Icon(Icons.phone_outlined),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: commercial,
                      decoration: const InputDecoration(
                        labelText: 'السجل التجاري',
                        prefixIcon: Icon(Icons.badge_outlined),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: tax,
                      decoration: const InputDecoration(
                        labelText: 'الرقم الضريبي',
                        prefixIcon: Icon(Icons.numbers_outlined),
                      ),
                    ),
                    const SizedBox(height: 14),
                    ListTile(
                      tileColor: _surfaceHigh,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      leading: const Icon(Icons.schedule, color: _primary),
                      title: const Text('تاريخ ووقت البرنامج'),
                      subtitle: Text(
                        DateFormat(
                          'yyyy/MM/dd - hh:mm a',
                          'en',
                        ).format(selectedDateTime),
                      ),
                      trailing: const Icon(Icons.edit_calendar_outlined),
                      onTap: () async {
                        final date = await showDatePicker(
                          context: context,
                          initialDate: selectedDateTime,
                          firstDate: DateTime(2020),
                          lastDate: DateTime(2100),
                        );
                        if (date == null || !context.mounted) return;
                        final time = await showTimePicker(
                          context: context,
                          initialTime: TimeOfDay.fromDateTime(selectedDateTime),
                        );
                        if (time == null) return;
                        refresh(
                          () => selectedDateTime = DateTime(
                            date.year,
                            date.month,
                            date.day,
                            time.hour,
                            time.minute,
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('إلغاء'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('حفظ الإعدادات'),
                ),
              ],
            ),
          ),
        ) ??
        false;
    if (saved) {
      final prefs = await AppDb.getInstance();
      _programClockOffset = selectedDateTime.difference(DateTime.now());
      await prefs.setString(
        'restaurant_name',
        name.text.trim().isEmpty ? 'RestoPOS' : name.text.trim(),
      );
      await prefs.setString('restaurant_address', address.text.trim());
      await prefs.setString('restaurant_phones', phones.text.trim());
      await prefs.setString('commercial_register', commercial.text.trim());
      await prefs.setString('tax_number', tax.text.trim());
      await prefs.setInt(
        'program_clock_offset_seconds',
        _programClockOffset.inSeconds,
      );
      if (logoBase64 != null)
        await prefs.setString('restaurant_logo_base64', logoBase64!);
      await _loadOrders();
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم حفظ بيانات المطعم والوقت')),
        );
    }
    name.dispose();
    address.dispose();
    phones.dispose();
    commercial.dispose();
    tax.dispose();
  }

  Future<void> _pickInlineLogo() async {
    final picked = await fp.FilePicker.pickFiles(
      type: fp.FileType.image,
      withData: true,
      lockParentWindow: true,
    );
    final bytes = picked?.files.single.bytes;
    if (bytes == null || !mounted) return;
    setState(() => _restaurantLogoBase64 = base64Encode(bytes));
  }

  Future<void> _pickInlineDateTime() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _settingsDateTime,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_settingsDateTime),
    );
    if (time == null || !mounted) return;
    setState(
      () => _settingsDateTime = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      ),
    );
  }

  Future<void> _saveInlineRestaurantSettings() async {
    final prefs = await AppDb.getInstance();
    _programClockOffset = _settingsDateTime.difference(DateTime.now());
    await prefs.setString(
      'restaurant_name',
      _settingsName.text.trim().isEmpty
          ? 'RestoPOS'
          : _settingsName.text.trim(),
    );
    await prefs.setString('restaurant_address', _settingsAddress.text.trim());
    await prefs.setStringList('restaurant_phone_numbers', _phoneNumbers);
    await prefs.setString('restaurant_phones', _phoneNumbers.join(' / '));
    await prefs.setString(
      'commercial_register',
      _settingsCommercial.text.trim(),
    );
    await prefs.setString('tax_number', _settingsTax.text.trim());
    await prefs.setInt(
      'program_clock_offset_seconds',
      _programClockOffset.inSeconds,
    );
    final logo = _restaurantLogoBase64;
    if (logo == null) {
      await prefs.remove('restaurant_logo_base64');
    } else {
      await prefs.setString('restaurant_logo_base64', logo);
    }
    await _loadOrders();
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حفظ جميع بيانات المطعم والإعدادات')),
      );
  }

  void _addPhoneNumber() {
    final value = _newPhoneNumber.text.trim();
    if (value.isEmpty || _phoneNumbers.contains(value)) return;
    setState(() {
      _phoneNumbers.add(value);
      _settingsPhones.text = _phoneNumbers.join(' / ');
      _newPhoneNumber.clear();
    });
  }

  Future<void> _exportFullBackup() async {
    try {
      final prefs = await AppDb.getInstance();
      final payload = {
        'format': 'RestoPOS_FULL_BACKUP',
        'schemaVersion': 1,
        'exportedAt': _appNow().toIso8601String(),
        'data': await prefs.exportSnapshot(),
      };
      final bytes = utf8.encode(
        const JsonEncoder.withIndent('  ').convert(payload),
      );
      final stamp = DateFormat('yyyy-MM-dd_HH-mm', 'en').format(_appNow());
      final path = await fp.FilePicker.saveFile(
        dialogTitle: 'حفظ النسخة الاحتياطية الكاملة',
        fileName: 'RestoPOS-Backup-$stamp.restopos',
        type: fp.FileType.custom,
        allowedExtensions: const ['restopos'],
        bytes: Uint8List.fromList(bytes),
        lockParentWindow: true,
      );
      if (path == null || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('تم تصدير النسخة الاحتياطية الكاملة بنجاح'),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      await _showDataError('تعذر تصدير النسخة الاحتياطية', error);
    }
  }

  Future<void> _importFullBackup() async {
    final picked = await fp.FilePicker.pickFiles(
      type: fp.FileType.custom,
      allowedExtensions: const ['restopos', 'json'],
      withData: true,
      lockParentWindow: true,
    );
    if (picked == null) return;
    try {
      final file = picked.files.single;
      final bytes =
          file.bytes ??
          (file.path == null ? null : await File(file.path!).readAsBytes());
      if (bytes == null)
        throw const FormatException('تعذر قراءة ملف النسخة الاحتياطية');
      final payload = jsonDecode(utf8.decode(bytes));
      if (payload is! Map<String, dynamic> ||
          payload['format'] != 'RestoPOS_FULL_BACKUP' ||
          payload['schemaVersion'] != 1 ||
          payload['data'] is! Map) {
        throw const FormatException(
          'هذا الملف ليس نسخة احتياطية صالحة من RestoPOS',
        );
      }
      final data = Map<String, dynamic>.from(payload['data'] as Map);
      if (!mounted) return;
      final confirmed =
          await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('استيراد نسخة احتياطية كاملة'),
              content: Text(
                'سيتم استبدال جميع بيانات النظام الحالية ببيانات النسخة المؤرخة ${payload['exportedAt'] ?? 'غير محدد'}.\n\nعدد سجلات التخزين: ${data.length}',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('إلغاء'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('استبدال واستيراد'),
                ),
              ],
            ),
          ) ??
          false;
      if (!confirmed) return;
      final prefs = await AppDb.getInstance();
      final rollback = await prefs.exportSnapshot();
      try {
        await prefs.importSnapshot(data);
      } catch (_) {
        await prefs.importSnapshot(rollback);
        rethrow;
      }
      await widget.onSystemDataChanged();
      if (!mounted) return;
      Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      await _showDataError('تعذر استيراد النسخة الاحتياطية', error);
    }
  }

  Future<void> _resetAllSystemData() async {
    final controller = TextEditingController();
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (context) => StatefulBuilder(
            builder: (context, refresh) => AlertDialog(
              title: const Text('إعادة ضبط جميع بيانات النظام'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'سيتم حذف المنتجات والأصناف والطلبات والشيفتات والمصروفات والطابعات وبيانات المطعم والإعدادات نهائيًا. يُفضّل تصدير نسخة احتياطية أولًا.',
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: controller,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'اكتب «حذف الكل» للتأكيد',
                    ),
                    onChanged: (_) => refresh(() {}),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('إلغاء'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: _danger),
                  onPressed: controller.text.trim() == 'حذف الكل'
                      ? () => Navigator.pop(context, true)
                      : null,
                  child: const Text('حذف جميع البيانات'),
                ),
              ],
            ),
          ),
        ) ??
        false;
    controller.dispose();
    if (!confirmed) return;
    final prefs = await AppDb.getInstance();
    await prefs.clear();
    await widget.onSystemDataChanged();
    if (!mounted) return;
    Navigator.pop(context);
  }

  Future<void> _showDataError(String title, Object error) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text('$error'),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('حسنًا'),
        ),
      ],
    ),
  );

  Widget _buildSettingsPage() => Padding(
    padding: const EdgeInsets.all(24),
    child: ListView(
      children: [
        const Text(
          'إعدادات المطعم',
          style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 20),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    InkWell(
                      onTap: _pickInlineLogo,
                      borderRadius: BorderRadius.circular(18),
                      child: Container(
                        width: 92,
                        height: 92,
                        decoration: BoxDecoration(
                          color: _surfaceHigh,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: _outline),
                        ),
                        child: _decodeMemoryImage(_restaurantLogoBase64) == null
                            ? const Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.add_photo_alternate_outlined,
                                    color: _primary,
                                  ),
                                  Text(
                                    'اللوجو',
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ],
                              )
                            : ClipRRect(
                                borderRadius: BorderRadius.circular(17),
                                child: Image(
                                  image: _decodeMemoryImage(
                                    _restaurantLogoBase64,
                                  )!,
                                  fit: BoxFit.cover,
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: TextField(
                        controller: _settingsName,
                        decoration: const InputDecoration(
                          labelText: 'اسم المطعم',
                          prefixIcon: Icon(Icons.restaurant),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _settingsAddress,
                        decoration: const InputDecoration(
                          labelText: 'العنوان',
                          prefixIcon: Icon(Icons.location_on_outlined),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _newPhoneNumber,
                                  keyboardType: TextInputType.phone,
                                  onSubmitted: (_) => _addPhoneNumber(),
                                  decoration: const InputDecoration(
                                    labelText: 'إضافة رقم هاتف',
                                    prefixIcon: Icon(Icons.phone_outlined),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              IconButton.filled(
                                onPressed: _addPhoneNumber,
                                tooltip: 'إضافة الرقم',
                                icon: const Icon(Icons.add),
                              ),
                            ],
                          ),
                          if (_phoneNumbers.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: _phoneNumbers
                                  .map(
                                    (number) => InputChip(
                                      label: Text(number),
                                      onDeleted: () => setState(() {
                                        _phoneNumbers.remove(number);
                                        _settingsPhones.text = _phoneNumbers
                                            .join(' / ');
                                      }),
                                    ),
                                  )
                                  .toList(),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _settingsCommercial,
                        decoration: const InputDecoration(
                          labelText: 'السجل التجاري',
                          prefixIcon: Icon(Icons.badge_outlined),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _settingsTax,
                        decoration: const InputDecoration(
                          labelText: 'الرقم الضريبي',
                          prefixIcon: Icon(Icons.numbers_outlined),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                ListTile(
                  tileColor: _surfaceHigh,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  leading: const Icon(Icons.schedule, color: _primary),
                  title: const Text('تاريخ ووقت البرنامج'),
                  subtitle: Text(
                    DateFormat(
                      'yyyy/MM/dd - hh:mm a',
                      'en',
                    ).format(_settingsDateTime),
                  ),
                  trailing: const Icon(Icons.edit_calendar_outlined),
                  onTap: _pickInlineDateTime,
                ),
                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    onPressed: _saveInlineRestaurantSettings,
                    icon: const Icon(Icons.save_outlined),
                    label: const Text('حفظ جميع البيانات'),
                  ),
                ),
              ],
            ),
          ),
        ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.lock_outline, color: _primary),
            title: const Text('PIN لوحة الإدارة'),
            subtitle: const Text(
              'غيّر رقم الدخول الافتراضي لحماية لوحة الإدارة',
            ),
            trailing: FilledButton(
              onPressed: _changeAdminPin,
              child: const Text('تغيير PIN'),
            ),
          ),
        ),
        const SizedBox(height: 12),
        const Text(
          'بيانات المنيو',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        Card(
          child: ListTile(
            leading: const Icon(Icons.restaurant_menu, color: _primary),
            title: Text('${_products.length} منتج'),
            subtitle: Text('${_categories.length} صنف'),
          ),
        ),
        const SizedBox(height: 12),
        const Text(
          'النسخ الاحتياطي وإعادة الضبط',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        Card(
          child: ListTile(
            leading: const Icon(Icons.cloud_download_outlined, color: _primary),
            title: const Text('تصدير نسخة احتياطية كاملة'),
            subtitle: const Text(
              'تشمل جميع بيانات وإعدادات النظام في ملف واحد',
            ),
            trailing: FilledButton.icon(
              onPressed: _exportFullBackup,
              icon: const Icon(Icons.download_outlined),
              label: const Text('تصدير'),
            ),
          ),
        ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.restore_page_outlined, color: _primary),
            title: const Text('استيراد نسخة احتياطية'),
            subtitle: const Text(
              'استبدال بيانات النظام الحالية بكل محتويات النسخة',
            ),
            trailing: OutlinedButton.icon(
              onPressed: _importFullBackup,
              icon: const Icon(Icons.upload_file_outlined),
              label: const Text('استيراد'),
            ),
          ),
        ),
        Card(
          color: _danger.withValues(alpha: .08),
          child: ListTile(
            leading: const Icon(Icons.delete_forever_outlined, color: _danger),
            title: const Text('إعادة ضبط جميع بيانات النظام'),
            subtitle: const Text('حذف كل البيانات والعودة إلى نظام فارغ'),
            trailing: FilledButton(
              onPressed: _resetAllSystemData,
              style: FilledButton.styleFrom(backgroundColor: _danger),
              child: const Text('ريست كامل'),
            ),
          ),
        ),
      ],
    ),
  );

  Widget _titledSection(String title, String subtitle, Widget body) => Padding(
    padding: const EdgeInsets.all(24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
        ),
        Text(subtitle, style: const TextStyle(color: _muted)),
        const SizedBox(height: 12),
        Expanded(child: body),
      ],
    ),
  );

  Widget _buildSection() => switch (_section) {
    _RestaurantAdminSection.dashboard => _buildDashboardPage(context),
    _RestaurantAdminSection.orders => _buildOrdersPage(),
    _RestaurantAdminSection.shifts => _buildShiftsPage(),
    _RestaurantAdminSection.products => _titledSection(
      'المنتجات',
      'إدارة منتجات المنيو وأسعارها وأحجامها',
      _buildProducts(),
    ),
    _RestaurantAdminSection.categories => _titledSection(
      'الأصناف',
      'تنظيم المنيو في أصناف مع صورة لكل صنف',
      _buildCategories(),
    ),
    _RestaurantAdminSection.addOns => _titledSection(
      'الإضافات',
      'الإضافات المتاحة على أي منتج وأسعارها',
      _buildAddOns(),
    ),
    _RestaurantAdminSection.customers => _buildCustomersPage(),
    _RestaurantAdminSection.areas => _buildAreasPage(),
    _RestaurantAdminSection.expenses => _buildExpensesPage(),
    _RestaurantAdminSection.reports => _buildReportsPage(),
    _RestaurantAdminSection.settings => _buildSettingsPage(),
  };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Row(
        children: [
          Container(
            width: 235,
            color: _surfaceLow,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 18),
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: _primaryContainer,
                          borderRadius: BorderRadius.circular(13),
                        ),
                        child: const Icon(
                          Icons.restaurant_rounded,
                          color: Color(0xFF1A1F26),
                        ),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'RestoPOS',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            Text(
                              'لوحة الإدارة',
                              style: TextStyle(color: _muted, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                const SizedBox(height: 10),
                for (final section in _RestaurantAdminSection.values)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 3,
                    ),
                    child: Material(
                      color: section == _section
                          ? _surfaceHighest
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => setState(() => _section = section),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 13,
                          ),
                          decoration: BoxDecoration(
                            border: BorderDirectional(
                              start: BorderSide(
                                color: section == _section
                                    ? _primary
                                    : Colors.transparent,
                                width: 3,
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                section.icon,
                                size: 21,
                                color: section == _section ? _primary : _muted,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  section.label,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: section == _section
                                        ? _primary
                                        : _muted,
                                    fontWeight: section == _section
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                const Spacer(),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: OutlinedButton.icon(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.point_of_sale_rounded),
                    label: const Text('العودة للكاشير'),
                  ),
                ),
              ],
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _buildSection(),
          ),
        ],
      ),
    );
  }
}

class _ReportPanel extends StatelessWidget {
  const _ReportPanel({required this.title, required this.children});
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      color: _surfaceLow,
      border: Border.all(color: _outline),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const Divider(height: 24),
        if (children.isEmpty)
          const Padding(
            padding: EdgeInsets.all(18),
            child: Text(
              'لا توجد بيانات',
              textAlign: TextAlign.center,
              style: TextStyle(color: _muted),
            ),
          )
        else
          ...children,
      ],
    ),
  );
}

class _ReportLine extends StatelessWidget {
  const _ReportLine({required this.label, required this.value});
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        Text(
          value,
          style: const TextStyle(color: _primary, fontWeight: FontWeight.bold),
        ),
      ],
    ),
  );
}

class _AdminCard extends StatelessWidget {
  const _AdminCard({
    required this.icon,
    required this.label,
    required this.value,
    this.accent = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool accent;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      color: _surfaceLow,
      border: Border.all(color: accent ? _primaryContainer : _outline),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      children: [
        CircleAvatar(
          backgroundColor: accent
              ? _primary.withValues(alpha: .14)
              : _surfaceHigh,
          child: Icon(icon, color: accent ? _primary : _muted),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(color: _muted, fontSize: 12)),
              const SizedBox(height: 4),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: accent ? _primary : null,
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _Header extends StatelessWidget {
  const _Header({
    required this.search,
    required this.cashierName,
    required this.shiftDuration,
    required this.onAdmin,
    required this.onPrinter,
    required this.onCloseShift,
  });
  final TextEditingController search;
  final String cashierName;
  final String shiftDuration;
  final VoidCallback onAdmin;
  final VoidCallback onPrinter;
  final VoidCallback onCloseShift;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 72,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
      decoration: const BoxDecoration(
        color: _surfaceLow,
        border: Border(bottom: BorderSide(color: _outline)),
      ),
      child: Row(
        children: [
          const Text(
            'RestoPOS',
            style: TextStyle(
              color: _primary,
              fontWeight: FontWeight.bold,
              fontSize: 22,
              letterSpacing: 1,
            ),
          ),
          if (_demoMode) ...[
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: _primary,
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Text(
                'نسخة تجريبية',
                style: TextStyle(
                  color: _surfaceLow,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
          const SizedBox(width: 18),
          const SizedBox(height: 34, child: VerticalDivider()),
          const CircleAvatar(
            backgroundColor: _surfaceHigh,
            child: Icon(Icons.person, color: _primary),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                cashierName,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              Text(
                'الكاشير • مدة الشيفت $shiftDuration',
                style: const TextStyle(color: _primary, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(width: 28),
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: TextField(
                controller: search,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search, color: _muted),
                  hintText: 'البحث عن منتج...',
                  suffixIcon: search.text.isEmpty
                      ? null
                      : IconButton(
                          onPressed: search.clear,
                          icon: const Icon(Icons.close),
                        ),
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
          ),
          const Spacer(),
          IconButton(
            tooltip: 'لوحة الإدارة',
            onPressed: onAdmin,
            icon: const Icon(
              Icons.admin_panel_settings_outlined,
              color: _primary,
            ),
          ),
          IconButton(
            tooltip: 'إعداد الطابعة',
            onPressed: onPrinter,
            icon: const Icon(Icons.print_outlined, color: _muted),
          ),
          IconButton(
            tooltip: 'إغلاق الشيفت',
            onPressed: onCloseShift,
            icon: const Icon(Icons.stop_circle_outlined, color: _danger),
          ),
          IconButton(
            tooltip: 'إغلاق',
            onPressed: () => windowManager.close(),
            icon: const Icon(Icons.power_settings_new, color: _danger),
          ),
        ],
      ),
    );
  }
}

class _ProductPickerDialog extends StatefulWidget {
  const _ProductPickerDialog({required this.products});
  final List<Product> products;

  @override
  State<_ProductPickerDialog> createState() => _ProductPickerDialogState();
}

class _ProductPickerDialogState extends State<_ProductPickerDialog> {
  String _search = '';
  Product? _selected;
  String? _selectedSize;
  int _qty = 1;

  @override
  Widget build(BuildContext context) {
    final filtered = widget.products
        .where(
          (p) =>
              _search.isEmpty ||
              p.name.contains(_search) ||
              p.category.contains(_search),
        )
        .toList();
    return AlertDialog(
      backgroundColor: _surfaceHigh,
      title: const Text('اختيار منتج'),
      content: SizedBox(
        width: 450,
        height: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'بحث...',
                prefixIcon: Icon(Icons.search),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _search = v.trim()),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: ListView.builder(
                itemCount: filtered.length,
                itemBuilder: (_, i) {
                  final p = filtered[i];
                  final selected = _selected?.id == p.id;
                  return ListTile(
                    dense: true,
                    selected: selected,
                    selectedTileColor: _primary.withValues(alpha: .12),
                    leading: p.imageBase64 != null
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: Image.memory(
                              base64Decode(p.imageBase64!),
                              width: 36,
                              height: 36,
                              fit: BoxFit.cover,
                            ),
                          )
                        : Icon(p.icon, color: _primary, size: 28),
                    title: Text(p.name, style: const TextStyle(fontSize: 13)),
                    subtitle: Text(
                      p.hasSizes
                          ? 'من ${_fmtPrice(p.sizes.map((s) => s.price).reduce((a, b) => a < b ? a : b))} ج.م'
                          : '${_fmtPrice(p.price)} ج.م',
                      style: const TextStyle(fontSize: 12, color: _muted),
                    ),
                    onTap: () => setState(() {
                      _selected = p;
                      _selectedSize = null;
                    }),
                  );
                },
              ),
            ),
            if (_selected != null) ...[
              const Divider(),
              Row(
                children: [
                  const Text(
                    'الكمية:',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                  ),
                  IconButton(
                    icon: const Icon(Icons.remove_circle_outline, size: 20),
                    onPressed: _qty > 1 ? () => setState(() => _qty--) : null,
                  ),
                  Text(
                    '$_qty',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.add_circle_outline, size: 20),
                    onPressed: () => setState(() => _qty++),
                  ),
                  const Spacer(),
                  if (_selected!.hasSizes)
                    DropdownButton<String>(
                      value: _selectedSize,
                      hint: const Text('الحجم', style: TextStyle(fontSize: 12)),
                      isDense: true,
                      items: _selected!.sizes
                          .map(
                            (s) => DropdownMenuItem(
                              value: s.name,
                              child: Text(
                                '${s.name} - ${_fmtPrice(s.price)} ج.م',
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (v) => setState(() => _selectedSize = v),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: _selected == null
              ? null
              : () {
                  final p = _selected!;
                  final price = p.hasSizes
                      ? p.priceForSize(_selectedSize)
                      : p.price;
                  Navigator.pop(context, {
                    'name': p.name,
                    'price': price,
                    'quantity': _qty,
                    'soldByWeight': p.soldByWeight,
                    'addOns': <dynamic>[],
                    'note': '',
                    if (_selectedSize != null) 'size': _selectedSize,
                  });
                },
          child: const Text('إضافة'),
        ),
      ],
    );
  }
}

class _ProductCard extends StatefulWidget {
  const _ProductCard({
    required this.product,
    required this.onTap,
    this.categoryImageProvider,
  });
  final Product product;
  final VoidCallback onTap;
  final ImageProvider? categoryImageProvider;

  @override
  State<_ProductCard> createState() => _ProductCardState();
}

class _ProductCardState extends State<_ProductCard> {
  ImageProvider? _cachedProvider;

  ImageProvider? _getEffective() {
    final imgB64 = widget.product.imageBase64;
    if (imgB64 != null) {
      _cachedProvider ??= MemoryImage(base64Decode(imgB64));
      return _cachedProvider;
    }
    return widget.categoryImageProvider;
  }

  @override
  Widget build(BuildContext context) {
    final effectiveProvider = _getEffective();
    return Material(
      color: _surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(14),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: effectiveProvider != null
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    Image(image: effectiveProvider, fit: BoxFit.cover),
                    Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: const [0, .35, 1],
                          colors: [
                            Colors.black.withValues(alpha: .05),
                            Colors.black.withValues(alpha: .45),
                            Colors.black.withValues(alpha: .88),
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              widget.product.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 18,
                                color: Colors.white,
                              ),
                            ),
                            if (widget.product.description.isNotEmpty)
                              Text(
                                widget.product.description,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: .85),
                                  fontSize: 13,
                                ),
                              ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: AlignmentDirectional.centerStart,
                                    child: Text(
                                      widget.product.hasSizes
                                          ? 'من ${_fmtPrice(widget.product.sizes.map((s) => s.price).reduce((a, b) => a < b ? a : b))} ج.م'
                                          : '${_fmtPrice(widget.product.price)} ج.م${widget.product.soldByWeight ? ' / كجم' : ''}',
                                      maxLines: 1,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 20,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.all(4),
                                  decoration: BoxDecoration(
                                    color: _primaryContainer,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: const Icon(
                                    Icons.add,
                                    color: Color(0xFF1A1F26),
                                    size: 19,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                )
              : Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: _outline),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          color: _surfaceHigh,
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: Icon(
                          widget.product.icon,
                          color: _primary,
                          size: 34,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              widget.product.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 18,
                              ),
                            ),
                            Text(
                              widget.product.description,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: _muted,
                                fontSize: 13,
                              ),
                            ),
                            const Spacer(),
                            Row(
                              children: [
                                Expanded(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: AlignmentDirectional.centerStart,
                                    child: Text(
                                      widget.product.hasSizes
                                          ? 'من ${_fmtPrice(widget.product.sizes.map((s) => s.price).reduce((a, b) => a < b ? a : b))} ج.م'
                                          : '${_fmtPrice(widget.product.price)} ج.م${widget.product.soldByWeight ? ' / كجم' : ''}',
                                      maxLines: 1,
                                      style: const TextStyle(
                                        color: _primary,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 20,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.all(4),
                                  decoration: BoxDecoration(
                                    color: _primaryContainer,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: const Icon(
                                    Icons.add,
                                    color: Color(0xFF1A1F26),
                                    size: 19,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}

class _OrderTypeButton extends StatelessWidget {
  const _OrderTypeButton({
    required this.type,
    required this.selected,
    required this.onTap,
  });
  final OrderType type;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(9),
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: selected ? _primaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Column(
        children: [
          Icon(
            type.icon,
            size: 19,
            color: selected ? const Color(0xFF1A1F26) : _muted,
          ),
          const SizedBox(height: 2),
          Text(
            type.label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: selected ? const Color(0xFF1A1F26) : _muted,
            ),
          ),
        ],
      ),
    ),
  );
}

class _CartCard extends StatelessWidget {
  const _CartCard({
    required this.line,
    required this.onMinus,
    required this.onPlus,
    required this.onDelete,
    required this.onAddOns,
    required this.onNote,
  });
  final CartLine line;
  final VoidCallback onMinus;
  final VoidCallback onPlus;
  final VoidCallback onDelete;
  final VoidCallback onAddOns;
  final VoidCallback onNote;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
    decoration: BoxDecoration(
      color: _surfaceHighest,
      border: Border.all(color: _outline),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${line.product.name}${line.sizeLabel}',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                  ),
                  if (line.selectedSize != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: _primary.withValues(alpha: .12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        line.selectedSize!,
                        style: const TextStyle(
                          fontSize: 12,
                          // Orange on the orange tint measured 4.1:1.
                          color: _primaryContainer,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Text(
              '${line.total.toStringAsFixed(2)} ج.م',
              style: const TextStyle(
                color: _primary,
                fontWeight: FontWeight.bold,
                fontSize: 17,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (line.addOns.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: line.addOns
                  .map(
                    (item) => Chip(
                      label: Text(
                        '${item.name} +${item.price.toStringAsFixed(2)}',
                      ),
                    ),
                  )
                  .toList(),
            ),
          ),
        if (line.note.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'ملاحظة: ${line.note}',
                style: const TextStyle(color: _primaryContainer, fontSize: 12),
              ),
            ),
          ),
        Row(
          children: [
            Container(
              decoration: BoxDecoration(
                color: _surface,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Row(
                children: [
                  IconButton(
                    onPressed: onMinus,
                    icon: const Icon(Icons.remove, size: 18),
                    constraints: const BoxConstraints.tightFor(
                      width: 34,
                      height: 34,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 32),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        line.quantityLabel,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: onPlus,
                    icon: const Icon(Icons.add, size: 18),
                    constraints: const BoxConstraints.tightFor(
                      width: 34,
                      height: 34,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                ],
              ),
            ),
            const Spacer(),
            IconButton(
              onPressed: onAddOns,
              tooltip: 'إضافات المنتج',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.add_circle_outline, color: _primary),
            ),
            IconButton(
              onPressed: onNote,
              tooltip: 'ملاحظة على المنتج',
              visualDensity: VisualDensity.compact,
              icon: const Icon(
                Icons.edit_note_outlined,
                color: _primaryContainer,
              ),
            ),
            IconButton(
              onPressed: onDelete,
              icon: const Icon(Icons.delete_outline, color: _danger),
              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
              padding: EdgeInsets.zero,
            ),
          ],
        ),
      ],
    ),
  );
}

class _EmptyCart extends StatelessWidget {
  const _EmptyCart();
  @override
  Widget build(BuildContext context) => const Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.shopping_basket_outlined, size: 58, color: _outline),
        SizedBox(height: 12),
        Text(
          'الطلب فارغ',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        SizedBox(height: 4),
        Text('اضغط على أي منتج لإضافته', style: TextStyle(color: _muted)),
      ],
    ),
  );
}

class _OrderNumberBadge extends StatelessWidget {
  const _OrderNumberBadge({required this.number});
  final Object? number;
  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minWidth: 56),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    decoration: BoxDecoration(
      color: _primaryContainer,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(
      '#$number',
      textAlign: TextAlign.center,
      maxLines: 1,
      style: const TextStyle(
        color: Color(0xFF1A1F26),
        fontWeight: FontWeight.bold,
        fontSize: 13,
      ),
    ),
  );
}

class _TotalRow extends StatelessWidget {
  const _TotalRow({required this.label, required this.value});
  final String label;
  final double value;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        Text(label, style: const TextStyle(color: _muted)),
        const Spacer(),
        Text(
          '${value.toStringAsFixed(2)} ج.م',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
      ],
    ),
  );
}

class _EditableFeeField extends StatelessWidget {
  const _EditableFeeField({
    required this.label,
    required this.controller,
    required this.onChanged,
  });
  final String label;
  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        Expanded(
          child: Text(label, style: const TextStyle(color: _muted)),
        ),
        SizedBox(
          width: 120,
          child: TextField(
            controller: controller,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.bold),
            decoration: InputDecoration(
              isDense: true,
              fillColor: _surface,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 8,
              ),
              hintText: '0.00',
              hintStyle: const TextStyle(color: _muted),
              suffixIcon: const Padding(
                padding: EdgeInsetsDirectional.only(end: 10),
                child: Text('ج.م', style: TextStyle(color: _muted)),
              ),
              suffixIconConstraints: const BoxConstraints(),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: _outline),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: _primary, width: 1.5),
              ),
            ),
            onChanged: onChanged,
          ),
        ),
      ],
    ),
  );
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => FilledButton.tonalIcon(
    onPressed: onTap,
    style: FilledButton.styleFrom(
      backgroundColor: _surfaceHigh,
      foregroundColor: _muted,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
    ),
    icon: Icon(icon),
    label: Text(label),
  );
}
