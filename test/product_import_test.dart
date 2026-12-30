import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fastswipe/core/basket_api/models/catalog_models.dart';
import 'package:fastswipe/core/files/xlsx_reader.dart';
import 'package:fastswipe/features/basket_admin/data/product_import.dart';
import 'package:flutter_test/flutter_test.dart';

/// The fixture is the real upload template filled with rows 3-10, floating
/// pictures over rows 3, 5 (dropped slightly high) and 12, and an Excel
/// "Place in Cell" picture in row 6.
void main() {
  List<ImportRow> parse(Uint8List bytes) => parseProductWorkbook(
        bytes,
        categories: const [
          ApiCategory(id: 7, key: 'fruits', name: 'Fruits & Vegetables', imageUrl: '', order: 0, subs: [], productCount: 0),
        ],
        subcategories: const [ApiSubcategory(id: 9, categoryId: 7, name: 'Fresh Vegetables', imageUrl: '', order: 0)],
        gstRates: const [ApiGstRate(id: 3, name: 'GST 5%', cgstPct: 2.5, sgstPct: 2.5)],
        existingSkus: const {'OLD-1'},
      );

  late Map<int, ImportRow> rows;
  setUpAll(() {
    rows = {for (final r in parse(File('test/fixtures/product_import.xlsx').readAsBytesSync())) r.number: r};
  });

  test('reads a full row and skips the sample row', () {
    expect(rows.keys, [3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]);
    expect(rows[3]!.problems, isEmpty);
    expect(rows[3]!.data, {
      'name': 'Item 3',
      'brand': 'Farm',
      'category': 7,
      'subcategory': 9,
      'pack': '1 kg',
      'sku': 'SKU-3',
      'hsn_code': '0702',
      'description': 'Nice',
      'mrp': 60,
      'price': 45,
      'cost_price': 35,
      'gst_slab': '5',
      'gst_rate': 3,
      'main_image_url': '',
      'best_before': '5 days',
      'expiry_date': '2027-12-31',
      'initial_stock': 100,
    });
  });

  test('optional cells may be blank and a link is kept', () {
    expect(rows[4]!.isReady, isTrue);
    expect(rows[4]!.photo, isNull);
    expect(rows[4]!.data['main_image_url'], 'https://cdn.test/a.jpg');
    expect(rows[4]!.data['subcategory'], isNull);
    expect(rows[4]!.data['initial_stock'], 0);
  });

  test('matches floating and in-cell pictures to their rows', () {
    for (final n in [3, 5, 6]) {
      expect(rows[n]!.isReady, isTrue, reason: 'row $n: ${rows[n]!.problems}');
      expect(rows[n]!.photo!.bytes.sublist(1, 4), 'PNG'.codeUnits);
    }
    expect(rows[6]!.photo!.filename, 'cell1.png');
  });

  test('reads other images, including one pasted at full size', () {
    expect([for (final p in rows[3]!.otherPhotos) p.bytes.length], hasLength(2));
    expect(rows[3]!.otherImageUrls, ['https://cdn.test/g1.jpg', 'https://cdn.test/g2.jpg']);
    expect(rows[4]!.otherPhotos, isEmpty);
  });

  test('reports a picture outside the image columns and a leftover sample link', () {
    expect(rows[11]!.problems.single, contains('not in an image column'));
    expect(rows[13]!.problems.single, contains('sample link'));
  });

  test('reports bad rows', () {
    expect(rows[7]!.problems, hasLength(4)); // category, MRP, GST, repeated SKU
    expect(rows[8]!.alreadyExists, isTrue);
    expect(rows[8]!.isReady, isFalse);
    expect(rows[9]!.problems, ['Price plus GST is more than the MRP']);
    expect(rows[10]!.problems, ['Product Name is missing']);
    expect(rows[12]!.problems.single, contains('no product details'));
  });

  test('rejects a file that is not a workbook', () {
    expect(() => parse(utf8.encode('hello')), throwsA(isA<ExcelImportException>()));
  });
}
