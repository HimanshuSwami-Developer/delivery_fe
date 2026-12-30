import 'package:fastswipe/core/basket_api/repositories/catalog_repository.dart';
import 'package:fastswipe/core/files/xlsx_reader.dart';

/// One line of an uploaded sheet as the import window sees it, whatever the
/// sheet holds (products, categories, subcategories).
class ImportTask {
  const ImportTask({
    required this.label,
    this.problems = const [],
    this.skipped = false,
    this.pictureCount = 0,
    required this.run,
  });

  /// e.g. "Row 5 (Fresh Tomato)".
  final String label;
  final List<String> problems;

  /// Nothing to do: it's in the app already.
  final bool skipped;
  final int pictureCount;

  /// Saves the row. Throws `ApiException` if it wasn't saved; returns a
  /// message if it was saved but something about it needs attention.
  final Future<String?> Function(CatalogRepository catalog) run;

  bool get isReady => problems.isEmpty && !skipped;
}

/// Photos bigger than this are rejected by the backend's host.
const _maxPhotoBytes = 4 * 1024 * 1024;
const _photoExtensions = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'tif', 'tiff', 'heic'};

/// Header/name comparison: ignores case and stray spaces.
String normalizeName(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

String rowLabel(int number, String name) => name.isEmpty ? 'Row $number' : 'Row $number ($name)';

/// Looks cells up by header text, so column order doesn't matter.
class SheetTable {
  SheetTable(this.sheet, {required List<String> required, Map<String, String> aliases = const {}}) {
    for (final e in (sheet.cells[1] ?? const <int, String>{}).entries) {
      final header = normalizeName(e.value);
      _columns[normalizeName(aliases[header] ?? header)] = e.key;
    }
    final missing = required.where((h) => column(h) == null).toList();
    if (missing.isNotEmpty) {
      throw ExcelImportException('These columns are missing: ${missing.join(', ')}. Use the upload template.');
    }
  }

  final XlsxSheet sheet;
  final _columns = <String, int>{};

  int? column(String header) => _columns[normalizeName(header)];

  String text(int row, String header) => (sheet.cells[row]?[column(header) ?? -1] ?? '').trim();

  /// Rows below the header with anything in them.
  List<int> get rows => {...sheet.cells.keys, ...sheet.pictures.keys}.where((r) => r > 1).toList()..sort();

  /// Whether the row has text outside the picture columns.
  bool hasText(int row, Iterable<String> pictureHeaders) {
    final ignored = {for (final h in pictureHeaders) column(h)};
    return (sheet.cells[row] ?? const <int, String>{})
        .entries
        .any((e) => !ignored.contains(e.key) && e.value.trim().isNotEmpty);
  }

  /// The usable picture in each of [headers]' columns (absent when there is
  /// none). Anything wrong with the row's pictures is added to [problems].
  Map<String, XlsxPicture> pictures(int row, List<String> headers, List<String> problems) {
    final result = <String, XlsxPicture>{};
    final byColumn = {...?sheet.pictures[row]};
    for (final header in headers) {
      final found = byColumn.remove(column(header));
      if (found == null) continue;
      final where = header.replaceAll(' (paste picture here)', '');
      final picture = found.first;
      if (found.length > 1) {
        problems.add('$where has ${found.length} pictures; keep only one in the cell');
      } else if (picture == null) {
        problems.add('$where could not be read; insert it again as a PNG or JPG');
      } else if (!_photoExtensions.contains(picture.filename.split('.').last.toLowerCase())) {
        problems.add('$where is not a supported picture type; use a PNG or JPG');
      } else if (picture.bytes.length > _maxPhotoBytes) {
        problems.add('$where is larger than 4 MB');
      } else {
        result[header] = picture;
      }
    }
    if (byColumn.isNotEmpty) problems.add('A picture is not in an image column; move it into one');
    return result;
  }
}

/// The links in the templates' sample rows.
bool isSampleLink(String url) => url.contains('://example.com/');

bool isImageLink(String url) {
  final uri = Uri.tryParse(url);
  return uri != null && (uri.isScheme('https') || uri.isScheme('http')) && uri.host.isNotEmpty && url.length <= 200;
}
