import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fastswipe/core/api/api_client.dart';
import 'package:fastswipe/features/basket_admin/cubit/basket_admin_cubit.dart';
import 'package:fastswipe/features/basket_admin/data/basket_admin_api.dart';
import 'package:fastswipe/features/basket_admin/data/category_import.dart';
import 'package:fastswipe/features/basket_admin/data/excel_export.dart';
import 'package:fastswipe/features/basket_admin/data/product_import.dart';
import 'package:fastswipe/features/basket_admin/presentation/widgets/import_excel_modal.dart';
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

const _product = {
  'id': 1, 'name': 'Tom & "Jerry" <1>', 'brand': 'B', 'category': 7, 'sub': 'Fresh Vegetables', 'subcategory': 9,
  'pack': '1 kg', 'sku': 'A1', 'mrp': 60, 'price': 45, 'cgst_pct': '2.50', 'sgst_pct': '2.50', 'hsn_code': '0702',
  'description': 'Line 1\nLine 2', 'cost_price': 30, 'main_image_url': 'https://cdn.test/m.jpg',
  'best_before': '5 days', 'expiry_date': '2027-12-31',
  'images': [
    {'id': 1, 'image_url': 'https://cdn.test/a,b.jpg', 'order': 0},
    {'id': 2, 'image_url': 'https://cdn.test/c.jpg', 'order': 1},
  ],
};

class _FilePicker extends FileSelectorPlatform {
  _FilePicker(this.bytes);
  final Uint8List bytes;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async =>
      XFile.fromData(bytes, name: 'products.xlsx');
}

/// Stands in for the backend; the subcategory the sheet uses is on page 2.
class _Backend implements HttpClientAdapter {
  final created = <Map<String, dynamic>>[];

  /// Every other write, as "METHOD path body".
  final writes = <String>[];
  int uploads = 0;
  bool withProduct = false;

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    Object page(List<Object> results, {bool more = false}) => {'count': 9, 'next': more ? 'x' : null, 'previous': null, 'results': results};
    var status = 200;
    final Object response;
    if (o.path == '/images/upload/') {
      uploads++;
      response = {'url': 'https://cdn.test/$uploads.png'};
    } else if (o.method == 'PATCH' || (o.method == 'POST' && o.path != '/products/')) {
      writes.add('${o.method} ${o.path} ${jsonEncode(o.data)}');
      response = {'id': 50 + writes.length, 'key': 'k', 'name': 'n', 'category': 7, ...o.data as Map};
    } else if (o.path == '/products/1/') {
      response = _product;
    } else if (o.path == '/products/' && o.method == 'GET' && withProduct) {
      response = page([_product]);
    } else if (o.path == '/stocks/') {
      response = page([
        if (withProduct) {'id': 1, 'product': 1, 'product_name': 'x', 'sku': 'A1', 'on_hand': 42, 'reserved': 0, 'reorder_level': 20, 'max_stock': 200, 'state': 'healthy'},
      ]);
    } else if (o.path == '/categories/') {
      response = page([{'id': 7, 'key': 'fruits', 'name': 'Fruits & Vegetables'}]);
    } else if (o.path == '/subcategories/') {
      response = o.queryParameters['page'] == 1
          ? page([{'id': 8, 'category': 7, 'name': 'Herbs'}], more: true)
          : page([{'id': 9, 'category': 7, 'name': 'Fresh Vegetables'}]);
    } else if (o.path == '/gst-rates/') {
      response = <Object>[];
    } else if (o.method == 'POST') {
      final data = Map<String, dynamic>.from(o.data as Map);
      if (data['sku'] == 'SKU-5') {
        status = 400;
        response = {'sku': ['Server said no.']};
      } else {
        created.add(data);
        response = {'id': created.length, ...data};
      }
    } else {
      response = page([]);
    }
    return ResponseBody.fromString(jsonEncode(response), status, headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    });
  }

  @override
  void close({bool force = false}) {}
}

/// Leaves google_fonts' downloads pending; a refused one fails the test.
class _NoNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _PendingHttpClient();
}

class _PendingHttpClient implements HttpClient {
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => Completer<HttpClientRequest>().future;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  late _Backend backend;
  late BasketAdminCubit cubit;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    HttpOverrides.global = _NoNetwork();
    backend = _Backend();
    final client = ApiClient(tokenScope: 'admin')..dio.httpClientAdapter = backend;
    cubit = BasketAdminCubit(BasketAdminApi(client: client));
    addTearDown(cubit.close);
  });

  Future<void> tapAndSettle(WidgetTester tester, String label) async {
    await tester.runAsync(() async {
      await tester.tap(find.text(label));
      await Future<void>.delayed(const Duration(seconds: 1));
    });
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> open(WidgetTester tester, Widget modal, String fixture) async {
    FileSelectorPlatform.instance = _FilePicker(File('test/fixtures/$fixture').readAsBytesSync());
    // Tall enough that no row of the result list is scrolled out of view.
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: BlocProvider.value(value: cubit, child: modal))));
    await tapAndSettle(tester, 'Choose Excel file');
  }

  testWidgets('imports good product rows with all their photos and lists the rest', (tester) async {
    await open(tester, const ImportExcelModal.products(), 'product_import.xlsx');
    // Row 8's SKU is new to this backend, so five rows are good.
    expect(find.text('5 rows ready to import, with 5 pasted pictures.'), findsOneWidget);
    expect(find.textContaining('Row 9 (Item 9): Price plus GST'), findsOneWidget);

    await tapAndSettle(tester, 'Import 5 rows');
    expect(find.text('4 rows imported.'), findsOneWidget);
    expect(find.text('Row 5 (Item 5): Server said no.'), findsOneWidget);
    expect([for (final p in backend.created) p['sku']], ['SKU-3', 'SKU-4', 'SKU-6', 'OLD-1']);
    expect(backend.created.first['subcategory'], 9);
    expect(backend.created.first['main_image_url'], 'https://cdn.test/1.png');
    expect(backend.created[1]['main_image_url'], 'https://cdn.test/a.jpg');
    expect(backend.writes, [
      for (final (i, url) in ['2.png', '3.png', 'g1.jpg', 'g2.jpg'].indexed)
        'POST /product-images/ {"product":1,"image_url":"https://cdn.test/$url","order":$i}',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('imports categories, then subcategories, and updates photos', (tester) async {
    await open(tester, const ImportExcelModal.categories(), 'category_import.xlsx');
    expect(find.textContaining('1 row skipped'), findsOneWidget);
    expect(find.text('Categories Row 6 (dairy): "dairy" is already in row 4'), findsOneWidget);
    expect(find.textContaining('Subcategories Row 6 (X): Category "Nowhere"'), findsOneWidget);

    await tapAndSettle(tester, 'Import 5 rows');
    expect(find.text('5 rows imported.'), findsOneWidget);
    expect(backend.writes, [
      'POST /categories/ {"key":"atta-rice-dal","name":"Atta, Rice & Dal","image_url":"https://cdn.test/atta.jpg"}',
      'POST /categories/ {"key":"dairy","name":"Dairy","image_url":"https://cdn.test/1.png"}',
      'POST /subcategories/ {"category":52,"name":"Milk","image_url":"https://cdn.test/2.png"}',
      'PATCH /subcategories/9/ {"image_url":"https://cdn.test/3.png"}',
      'PATCH /subcategories/8/ {"image_url":"https://cdn.test/herbs.jpg"}',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('exported files import back unchanged', (tester) async {
    await tester.runAsync(() async {
      backend.withProduct = true;
      final catalog = cubit.api.catalog;
      final categories = await catalog.fetchCategories();
      final subcategories = await catalog.fetchSubcategories();

      final products = await exportProducts(catalog);
      final row = parseProductWorkbook(
        products,
        categories: categories,
        subcategories: subcategories,
        gstRates: const [],
        existingSkus: const {},
      ).single;
      expect(row.problems, isEmpty);
      expect(row.otherImageUrls, ['https://cdn.test/a,b.jpg', 'https://cdn.test/c.jpg']);
      expect(row.data, {
        'name': 'Tom & "Jerry" <1>', 'brand': 'B', 'category': 7, 'subcategory': 9, 'pack': '1 kg', 'sku': 'A1',
        'hsn_code': '0702', 'description': 'Line 1\nLine 2', 'mrp': 60, 'price': 45, 'cost_price': 30,
        'gst_slab': '5', 'gst_rate': null, 'main_image_url': 'https://cdn.test/m.jpg', 'best_before': '5 days',
        'expiry_date': '2027-12-31', 'initial_stock': 42,
      });

      final exported = await exportCategories(catalog);
      final tasks = parseCategoryWorkbook(exported, categories: categories, subcategories: subcategories);
      expect(tasks, hasLength(3));
      expect(tasks.every((t) => t.skipped && t.problems.isEmpty), isTrue);

      final blank = await productTemplate(catalog);
      if (Platform.environment['EXPORT_DIR'] case final dir?) {
        File('$dir/out_products.xlsx').writeAsBytesSync(products);
        File('$dir/out_categories.xlsx').writeAsBytesSync(exported);
        File('$dir/out_blank.xlsx').writeAsBytesSync(blank);
      }
    });
  });
}
