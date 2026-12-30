import 'dart:typed_data';

import 'package:fastswipe/core/api/api_exception.dart';
import 'package:fastswipe/core/basket_api/models/catalog_models.dart';
import 'package:fastswipe/core/basket_api/repositories/catalog_repository.dart';
import 'package:fastswipe/core/files/xlsx_reader.dart';
import 'package:fastswipe/features/basket_admin/data/excel_import.dart';

const _hCategory = 'Category Name';
const _hSubcategory = 'Subcategory Name';

/// Reads a filled-in `Category_Upload_Template.xlsx`. Names new to the app
/// are created; for ones it already has, only the photo is updated, and
/// only when the sheet gives a different one.
///
/// Tasks must run in order: subcategories may belong to a category created
/// by an earlier task.
List<ImportTask> parseCategoryWorkbook(
  Uint8List bytes, {
  required List<ApiCategory> categories,
  required List<ApiSubcategory> subcategories,
}) {
  final reader = XlsxReader.open(bytes);
  final tasks = <ImportTask>[];

  final keys = {for (final c in categories) c.key};
  final idByName = {for (final c in categories) normalizeName(c.name): c.id};
  final listed = <String, int>{};

  final categoryTable = SheetTable(reader.readSheet('Categories'), required: const [_hCategory]);
  for (final row in _rows(categoryTable, 'Category', sampleName: 'Fruits & Vegetables', nameHeader: _hCategory)) {
    final name = categoryTable.text(row.number, _hCategory);
    final id = normalizeName(name);
    if (name.isEmpty) {
      row.problems.add('$_hCategory is missing');
    } else {
      if (name.length > 100) row.problems.add('$_hCategory is longer than 100 characters');
      final first = listed[id];
      if (first != null) row.problems.add('"$name" is already in row $first');
      listed.putIfAbsent(id, () => row.number);
    }
    final existing = categories.where((c) => normalizeName(c.name) == id).firstOrNull;
    tasks.add(row.task(
      label: 'Categories ${rowLabel(row.number, name)}',
      currentUrl: existing?.imageUrl,
      save: (catalog, url) async {
        if (existing != null) {
          await catalog.updateCategory(existing.key, {'image_url': url});
          return;
        }
        final key = _newKey(name, keys);
        final created = await catalog.createCategory({'key': key, 'name': name, 'image_url': url});
        keys.add(key);
        idByName[id] = created.id;
      },
    ));
  }

  final seen = <(String, String), int>{};
  final subTable = SheetTable(reader.readSheet('Subcategories'), required: const [_hCategory, _hSubcategory]);
  for (final row in _rows(subTable, 'Subcategory', sampleName: 'Fresh Vegetables', nameHeader: _hSubcategory)) {
    final categoryName = subTable.text(row.number, _hCategory);
    final name = subTable.text(row.number, _hSubcategory);
    final parent = normalizeName(categoryName);
    if (categoryName.isEmpty) {
      row.problems.add('$_hCategory is missing');
    } else if (!idByName.containsKey(parent) && !listed.containsKey(parent)) {
      row.problems.add('Category "$categoryName" is not in the app or on the Categories sheet');
    }
    if (name.isEmpty) {
      row.problems.add('$_hSubcategory is missing');
    } else {
      if (name.length > 100) row.problems.add('$_hSubcategory is longer than 100 characters');
      final first = seen[(parent, normalizeName(name))];
      if (first != null) row.problems.add('"$name" is already in row $first');
      seen.putIfAbsent((parent, normalizeName(name)), () => row.number);
    }
    final existing = subcategories
        .where((s) => s.categoryId == idByName[parent] && normalizeName(s.name) == normalizeName(name))
        .firstOrNull;
    tasks.add(row.task(
      label: 'Subcategories ${rowLabel(row.number, name)}',
      currentUrl: existing?.imageUrl,
      // Checked before the photo is uploaded.
      precheck: () {
        if (idByName[parent] == null) throw ApiException('Its category "$categoryName" was not added');
      },
      save: (catalog, url) => existing != null
          ? catalog.updateSubcategory(existing.id, {'image_url': url})
          : catalog.createSubcategory({'category': idByName[parent], 'name': name, 'image_url': url}),
    ));
  }
  return tasks;
}

/// The photo half of a row, which both sheets share.
class _Row {
  _Row(this.number, this.url, this.picture, this.problems);
  final int number;
  final String url;
  final XlsxPicture? picture;
  final List<String> problems;

  /// [currentUrl] is null when the entry isn't in the app yet.
  ImportTask task({
    required String label,
    required String? currentUrl,
    void Function()? precheck,
    required Future<void> Function(CatalogRepository catalog, String url) save,
  }) {
    return ImportTask(
      label: label,
      problems: problems,
      skipped: currentUrl != null && picture == null && (url.isEmpty || url == currentUrl),
      pictureCount: picture == null ? 0 : 1,
      run: (catalog) async {
        precheck?.call();
        final picture = this.picture;
        await save(catalog, picture == null ? url : await catalog.uploadImage(picture.bytes, picture.filename));
        return null;
      },
    );
  }
}

Iterable<_Row> _rows(SheetTable table, String prefix, {required String sampleName, required String nameHeader}) sync* {
  final urlHeader = '$prefix Image URL';
  final pictureHeader = '$prefix Image (paste picture here)';
  for (final r in table.rows) {
    if (!table.hasText(r, [pictureHeader]) && table.sheet.pictures[r] == null) continue;
    final url = table.text(r, urlHeader);
    final problems = <String>[];
    final picture = table.pictures(r, [pictureHeader], problems)[pictureHeader];
    if (picture == null && isSampleLink(url)) {
      if (table.text(r, nameHeader) == sampleName) continue; // the sample row, left in place
      problems.add('$urlHeader is still the sample link; replace or clear it');
    } else if (picture == null && url.isNotEmpty && !isImageLink(url)) {
      problems.add('$urlHeader must be a full https link of up to 200 characters');
    }
    yield _Row(r, url, picture, problems);
  }
}

/// "Atta, Rice & Dal" -> "atta-rice-dal", numbered if that's taken. Names
/// with no Latin letters or digits fall back to "category".
String _newKey(String name, Set<String> taken) {
  var base = name.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
  if (base.isEmpty) base = 'category';
  if (base.length > 45) base = base.substring(0, 45);
  var key = base;
  for (var n = 2; taken.contains(key); n++) {
    key = '$base-$n';
  }
  return key;
}
