import 'dart:typed_data';

import 'package:fastswipe/core/basket_api/models/catalog_models.dart';
import 'package:fastswipe/core/basket_api/repositories/catalog_repository.dart';
import 'package:fastswipe/core/files/xlsx_template.dart';
import 'package:flutter/services.dart' show rootBundle;

const xlsxMimeType = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

Future<Uint8List> _asset(String name) async {
  final data = await rootBundle.load('assets/templates/$name');
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

Future<Uint8List> categoryTemplate() => _asset('category_upload_template.xlsx');

/// The blank product template, with the Category dropdown listing the
/// app's real categories.
Future<Uint8List> productTemplate(CatalogRepository catalog) async {
  final (bytes, categories) = await (_asset('product_upload_template.xlsx'), catalog.fetchCategories()).wait;
  return (XlsxTemplate(bytes)..setRows('Lists', _names(categories))).encode();
}

List<List<Object?>> _names(List<ApiCategory> categories) => [for (final c in categories) [c.name]];

/// Every category and subcategory, in the upload template's format. Photos
/// are exported as links.
Future<Uint8List> exportCategories(CatalogRepository catalog) async {
  final (bytes, categories, subcategories) =
      await (categoryTemplate(), catalog.fetchCategories(), catalog.fetchSubcategories()).wait;
  final template = XlsxTemplate(bytes)
    ..setRows('Categories', [for (final c in categories) [c.name, c.imageUrl, null]])
    ..setRows('Subcategories', [
      for (final c in categories)
        for (final s in subcategories)
          if (s.categoryId == c.id) [c.name, s.name, s.imageUrl, null],
    ]);
  return template.encode();
}

/// Every product, in the upload template's format. Photos are exported as
/// links; "Initial Stock" is the stock on hand now.
Future<Uint8List> exportProducts(CatalogRepository catalog) async {
  final (bytes, categories, listed, stock) = await (
    _asset('product_upload_template.xlsx'),
    catalog.fetchCategories(),
    catalog.fetchProducts(ordering: 'name'),
    _stockByProduct(catalog),
  ).wait;

  // The list endpoint leaves out description, HSN, cost and gallery, so
  // each product's detail is needed; a few at a time.
  final products = <ApiProduct>[];
  const batch = 8;
  for (var i = 0; i < listed.length; i += batch) {
    products.addAll(await Future.wait([for (final p in listed.skip(i).take(batch)) catalog.fetchProduct(p.id)]));
  }

  final categoryNames = {for (final c in categories) c.id: c.name};
  final template = XlsxTemplate(bytes)
    ..setRows('Lists', _names(categories))
    ..setRows('Products', [
      for (final p in products)
        [
          p.name,
          p.brand,
          categoryNames[p.categoryId],
          p.sub,
          p.pack,
          p.sku,
          p.hsnCode,
          p.description,
          p.mrp,
          p.price,
          p.costPrice,
          p.cgstPct + p.sgstPct,
          stock[p.id],
          p.bestBefore,
          p.expiryDate,
          p.mainImageUrl,
          null, null, null, null, null, // picture columns
          p.images.map((i) => i.imageUrl).join('\n'),
        ],
    ]);
  return template.encode();
}

Future<Map<int, int>> _stockByProduct(CatalogRepository catalog) async {
  final result = <int, int>{};
  for (var page = 1; ; page++) {
    final stocks = await catalog.fetchStocks(page: page, pageSize: 200);
    for (final s in stocks.items) {
      result[s.productId] = s.onHand;
    }
    if (!stocks.hasNext) return result;
  }
}
