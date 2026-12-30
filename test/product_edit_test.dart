import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fastswipe/core/api/api_client.dart';
import 'package:fastswipe/core/basket_api/models/catalog_models.dart';
import 'package:fastswipe/features/basket_admin/cubit/basket_admin_cubit.dart';
import 'package:fastswipe/features/basket_admin/data/basket_admin_api.dart';
import 'package:fastswipe/features/basket_admin/presentation/screens/admin_product_new_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

const _listed = {
  'id': 1, 'name': 'Rice', 'brand': 'B', 'category': 7, 'pack': '1 kg', 'sku': 'A1', 'mrp': 100, 'price': 50,
  'gst_slab': '18', 'cgst_pct': '9.00', 'sgst_pct': '9.00',
};
const _detail = {..._listed, 'description': 'Long grain', 'hsn_code': '1006', 'cost_price': 30};

class _Backend implements HttpClientAdapter {
  Map<String, dynamic>? saved;
  bool detailFails = false;

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    var status = 200;
    Object response = {'count': 0, 'next': null, 'results': <Object>[]};
    if (o.path == '/products/1/' && o.method == 'GET') {
      if (detailFails) status = 500;
      response = detailFails ? {'detail': 'Server down.'} : _detail;
    } else if (o.path == '/products/1/') {
      saved = Map<String, dynamic>.from(o.data as Map);
      response = _detail;
    } else if (o.path == '/gst-rates/') {
      response = [
        {'id': 1, 'name': 'GST 5%', 'cgst_pct': '2.50', 'sgst_pct': '2.50'},
        {'id': 2, 'name': 'GST 18%', 'cgst_pct': '9.00', 'sgst_pct': '9.00'},
      ];
    } else if (o.path == '/categories/') {
      response = [{'id': 7, 'key': 'rice', 'name': 'Rice'}];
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

  Future<void> settle(WidgetTester tester, [Future<void> Function()? action]) async {
    await tester.runAsync(() async {
      await action?.call();
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> openEditor(WidgetTester tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    HttpOverrides.global = _NoNetwork();
    final client = ApiClient(tokenScope: 'admin')..dio.httpClientAdapter = backend;
    final cubit = BasketAdminCubit(BasketAdminApi(client: client));
    addTearDown(cubit.close);
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      cubit.goProductNew(product: ApiProduct.fromJson(_listed));
      await cubit.loadCategories();
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: BlocProvider.value(value: cubit, child: const AdminProductNewView())),
    ));
    await settle(tester);
  }

  setUp(() => backend = _Backend());

  testWidgets('saving an edit keeps description, HSN, cost and GST', (tester) async {
    await openEditor(tester);
    await settle(tester, () => tester.tap(find.text('Save changes')));
    expect(backend.saved, containsPair('description', 'Long grain'));
    expect(backend.saved, containsPair('hsn_code', '1006'));
    expect(backend.saved, containsPair('cost_price', 30));
    expect(backend.saved, containsPair('gst_rate', 2));
  });

  testWidgets('cannot save until the details have loaded', (tester) async {
    backend.detailFails = true;
    await openEditor(tester);
    expect(find.text('Save changes'), findsNothing);
    backend.detailFails = false;
    await settle(tester, () => tester.tap(find.text('Try again')));
    expect(backend.saved, isNull);
    expect(find.text('Save changes'), findsOneWidget);
    expect(find.text('Long grain'), findsOneWidget);
  });
}
