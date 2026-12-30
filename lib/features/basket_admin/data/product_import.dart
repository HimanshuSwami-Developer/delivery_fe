import 'dart:typed_data';

import 'package:fastswipe/core/api/api_exception.dart';
import 'package:fastswipe/core/basket_api/models/catalog_models.dart';
import 'package:fastswipe/core/basket_api/repositories/catalog_repository.dart';
import 'package:fastswipe/core/files/xlsx_reader.dart';
import 'package:fastswipe/features/basket_admin/data/excel_import.dart';

/// Reads a filled-in `Product_Upload_Template.xlsx`, pictures included.
///
/// Done on the device rather than by posting the workbook to the backend:
/// a sheet full of photos easily exceeds the host's request-size limit,
/// while one photo at a time through `uploadImage` doesn't.

/// One product row, already checked against the live catalog.
class ImportRow {
  const ImportRow({
    required this.number,
    required this.name,
    required this.data,
    required this.photo,
    this.otherPhotos = const [],
    this.otherImageUrls = const [],
    required this.problems,
    required this.alreadyExists,
  });

  /// Row number as shown in Excel.
  final int number;
  final String name;

  /// Body for `createProduct`; `main_image_url` is replaced by the uploaded
  /// URL when there's a [photo]. Only meaningful when [problems] is empty.
  final Map<String, dynamic> data;
  final XlsxPicture? photo;

  /// Gallery photos: pasted ones first, then links.
  final List<XlsxPicture> otherPhotos;
  final List<String> otherImageUrls;
  final List<String> problems;

  /// The SKU is already in the catalog, so the row is skipped. This is what
  /// makes it safe to import a corrected copy of the same file again.
  final bool alreadyExists;

  bool get isReady => problems.isEmpty && !alreadyExists;

  ImportTask toTask() => ImportTask(
        label: rowLabel(number, name),
        problems: problems,
        skipped: alreadyExists,
        pictureCount: otherPhotos.length + (photo == null ? 0 : 1),
        run: _save,
      );

  Future<String?> _save(CatalogRepository catalog) async {
    // Every upload happens before the product is created, so a failed one
    // leaves nothing half-saved and the row can simply be imported again.
    final body = {...data};
    if (photo case final photo?) body['main_image_url'] = await catalog.uploadImage(photo.bytes, photo.filename);
    final gallery = [
      for (final p in otherPhotos) await catalog.uploadImage(p.bytes, p.filename),
      ...otherImageUrls,
    ];
    final product = await catalog.createProduct(body);
    try {
      for (var i = 0; i < gallery.length; i++) {
        await catalog.addProductImage(product.id, gallery[i], order: i);
      }
    } on ApiException catch (e) {
      return 'Added, but not all of its other images were saved (${e.message}). Add them from Edit product';
    }
    return null;
  }
}

const _gstSlabs = {'0', '5', '12', '18'};

const _hName = 'Product Name';
const _hBrand = 'Brand';
const _hCategory = 'Category';
const _hSubcategory = 'Subcategory';
const _hPack = 'Pack Size';
const _hSku = 'SKU Code';
const _hHsn = 'HSN Code';
const _hDescription = 'Description';
const _hMrp = 'MRP (₹)';
const _hPrice = 'Selling Price before GST (₹)';
const _hCost = 'Cost Price (₹)';
const _hGst = 'GST %';
const _hStock = 'Initial Stock';
const _hBestBefore = 'Best Before';
const _hExpiry = 'Expiry Date';
const _hImageUrl = 'Thumbnail Image URL';
const _hImage = 'Thumbnail Image (paste picture here)';
const _hOtherUrls = 'Other Image URLs';
const _hOtherImages = [
  'Other Image 1 (paste picture here)',
  'Other Image 2 (paste picture here)',
  'Other Image 3 (paste picture here)',
  'Other Image 4 (paste picture here)',
];

/// Column names used by earlier copies of the template.
const _aliases = {
  'main image url': _hImageUrl,
  'main image (paste picture here)': _hImage,
};
const _requiredHeaders = [_hName, _hCategory, _hPack, _hSku, _hMrp, _hPrice, _hGst];

List<ImportRow> parseProductWorkbook(
  Uint8List bytes, {
  required List<ApiCategory> categories,
  required List<ApiSubcategory> subcategories,
  required List<ApiGstRate> gstRates,
  required Set<String> existingSkus,
}) {
  final sheet = XlsxReader.open(bytes).readSheet('Products');
  final table = SheetTable(sheet, required: _requiredHeaders, aliases: _aliases);
  const pictureHeaders = [_hImage, ..._hOtherImages];
  final seenSkus = <String, int>{};
  final rows = <ImportRow>[];

  for (final r in table.rows) {
    String text(String header) => table.text(r, header);
    final hasText = table.hasText(r, pictureHeaders);
    if (!hasText && sheet.pictures[r] == null) continue;

    final sku = text(_hSku);
    final imageUrl = text(_hImageUrl);
    // The template's own sample row, left in place.
    if (sku == 'VEG-TOMATO-1KG' && isSampleLink(imageUrl)) continue;

    if (!hasText) {
      rows.add(ImportRow(
        number: r,
        name: '',
        data: const {},
        photo: null,
        problems: const ['There is a picture here but no product details'],
        alreadyExists: false,
      ));
      continue;
    }

    final problems = <String>[];

    String field(String header, int maxLength) {
      final v = text(header);
      if (v.isEmpty && _requiredHeaders.contains(header)) problems.add('$header is missing');
      if (v.length > maxLength) problems.add('$header is longer than $maxLength characters');
      return v;
    }

    int? whole(String header) {
      final v = text(header);
      if (v.isEmpty) {
        if (_requiredHeaders.contains(header)) problems.add('$header is missing');
        return null;
      }
      final n = int.tryParse(v);
      if (n == null || n < 0) {
        problems.add('$header must be a whole number, not "$v"');
        return null;
      }
      return n;
    }

    final name = field(_hName, 255);
    final brand = field(_hBrand, 100);
    final categoryName = field(_hCategory, 100);
    final subcategoryName = text(_hSubcategory);
    final pack = field(_hPack, 50);
    field(_hSku, 30);
    final hsn = field(_hHsn, 20);
    final mrp = whole(_hMrp);
    final price = whole(_hPrice);
    final cost = whole(_hCost);
    final stock = whole(_hStock);
    final bestBefore = field(_hBestBefore, 100);

    final category = categories.where((c) => normalizeName(c.name) == normalizeName(categoryName)).firstOrNull;
    if (categoryName.isNotEmpty && category == null) problems.add('Category "$categoryName" does not exist in the app');

    ApiSubcategory? subcategory;
    if (subcategoryName.isNotEmpty && category != null) {
      subcategory = subcategories
          .where((s) => s.categoryId == category.id && normalizeName(s.name) == normalizeName(subcategoryName))
          .firstOrNull;
      if (subcategory == null) problems.add('Subcategory "$subcategoryName" does not exist under ${category.name}');
    }

    // Prefer the admin-defined rate, ideally with the even CGST/SGST split
    // the template promises; the fixed slab covers the rest.
    final gst = text(_hGst).replaceAll('%', '').trim();
    final gstPct = double.tryParse(gst);
    final matching = gstRates.where((g) => gstPct != null && (g.totalPct - gstPct).abs() < 0.001);
    final rate = matching.where((g) => g.cgstPct == g.sgstPct).firstOrNull ?? matching.firstOrNull;
    if (gst.isEmpty) {
      problems.add('$_hGst is missing');
    } else if (gstPct == null || (rate == null && !_gstSlabs.contains(gst))) {
      problems.add('$_hGst must be 0, 5, 12, 18 or one of your GST rates, not "$gst"');
    } else if (mrp != null && price != null && (price * (100 + gstPct) / 100).round() > mrp) {
      problems.add('Price plus GST is more than the MRP');
    }

    String? expiry;
    final expiryText = text(_hExpiry);
    if (expiryText.isNotEmpty) {
      expiry = _isoDate(expiryText, date1904: sheet.date1904);
      if (expiry == null) problems.add('$_hExpiry must be a date like 2027-12-31, not "$expiryText"');
    }

    final exists = existingSkus.contains(sku);
    if (sku.isNotEmpty) {
      final first = seenSkus[sku];
      if (first != null) {
        problems.add('SKU "$sku" is already used in row $first');
      } else {
        seenSkus[sku] = r;
      }
    }

    final pictures = table.pictures(r, pictureHeaders, problems);
    final photo = pictures.remove(_hImage);
    if (photo == null && isSampleLink(imageUrl)) {
      problems.add('$_hImageUrl is still the sample link; replace or clear it');
    } else if (photo == null && imageUrl.isNotEmpty && !isImageLink(imageUrl)) {
      problems.add('$_hImageUrl must be a full https link of up to 200 characters');
    }
    final otherUrls = text(_hOtherUrls).split(RegExp(r'[\s,;]+(?=https?://)|\s+')).where((u) => u.isNotEmpty).toList();
    if (otherUrls.any(isSampleLink)) {
      problems.add('$_hOtherUrls still has the sample links; replace or clear them');
    } else if (!otherUrls.every(isImageLink)) {
      problems.add('$_hOtherUrls must be full https links of up to 200 characters, one per line');
    }

    rows.add(ImportRow(
      number: r,
      name: name,
      photo: photo,
      otherPhotos: pictures.values.toList(),
      otherImageUrls: otherUrls,
      problems: problems,
      alreadyExists: exists,
      data: {
        'name': name,
        'brand': brand,
        'category': category?.id,
        'subcategory': subcategory?.id,
        'pack': pack,
        'sku': sku,
        'hsn_code': hsn,
        'description': text(_hDescription),
        'mrp': mrp,
        'price': price,
        'cost_price': cost,
        if (_gstSlabs.contains(gst)) 'gst_slab': gst,
        'gst_rate': rate?.id,
        'main_image_url': photo == null ? imageUrl : '',
        'best_before': bestBefore,
        'expiry_date': expiry,
        'initial_stock': stock ?? 0,
      },
    ));
  }
  return rows;
}

/// Accepts an Excel date serial or typed `YYYY-MM-DD` text.
String? _isoDate(String value, {required bool date1904}) {
  final DateTime date;
  final serial = double.tryParse(value);
  if (serial != null) {
    if (serial < 1 || serial > 2958465) return null;
    date = DateTime.utc(date1904 ? 1904 : 1899, date1904 ? 1 : 12, date1904 ? 1 : 30).add(Duration(days: serial.floor()));
  } else {
    final m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})$').firstMatch(value);
    if (m == null) return null;
    final month = int.parse(m[2]!), day = int.parse(m[3]!);
    date = DateTime.utc(int.parse(m[1]!), month, day);
    if (date.month != month || date.day != day) return null;
  }
  return '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
}

