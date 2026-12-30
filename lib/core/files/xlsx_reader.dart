import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

/// The file as a whole can't be used (wrong file type, missing columns).
class ExcelImportException implements Exception {
  const ExcelImportException(this.message);
  final String message;
  @override
  String toString() => message;
}

class XlsxPicture {
  const XlsxPicture(this.bytes, this.filename);
  final Uint8List bytes;
  final String filename;
}

class XlsxSheet {
  /// Row number -> column index (A = 1) -> text.
  final cells = <int, Map<int, String>>{};

  /// Row number -> column index -> pictures on that cell, whether floating
  /// over it or placed inside it. A null entry is a picture that's there but
  /// can't be read.
  final pictures = <int, Map<int, List<XlsxPicture?>>>{};
  bool date1904 = false;

  void _addPicture(int row, int column, XlsxPicture? picture) =>
      ((pictures[row] ??= {})[column] ??= []).add(picture);
}

class XlsxReader {
  XlsxReader(Uint8List bytes) {
    for (final f in ZipDecoder().decodeBytes(bytes)) {
      if (f.isFile) _files[f.name] = f;
    }
  }

  final _files = <String, ArchiveFile>{};

  XmlDocument? _xml(String path) {
    final bytes = _files[path]?.readBytes();
    return bytes == null ? null : XmlDocument.parse(utf8.decode(bytes));
  }

  XlsxPicture? _photo(String? path) {
    final bytes = _files[path]?.readBytes();
    return bytes == null ? null : XlsxPicture(bytes, path!.split('/').last);
  }

  /// Relationship id -> target path, for the part at [path].
  Map<String, String> _rels(String path) {
    final slash = path.lastIndexOf('/');
    final dir = path.substring(0, slash);
    final doc = _xml('$dir/_rels/${path.substring(slash + 1)}.rels');
    return {
      for (final r in _all(doc, 'Relationship'))
        if (r.getAttribute('TargetMode') != 'External')
          r.getAttribute('Id')!: Uri.parse('/$dir/').resolve(r.getAttribute('Target')!).path.substring(1),
    };
  }

  /// Throws [ExcelImportException] with a message fit for the user.
  static XlsxReader open(Uint8List bytes) {
    try {
      return XlsxReader(bytes);
    } catch (_) {
      throw const ExcelImportException(_unreadable);
    }
  }

  static const _unreadable = 'This file could not be read. Save it as an Excel .xlsx file and try again.';

  XlsxSheet readSheet(String name) {
    try {
      return _readSheet(name);
    } on ExcelImportException {
      rethrow;
    } catch (_) {
      throw const ExcelImportException(_unreadable);
    }
  }

  XlsxSheet _readSheet(String name) {
    const workbookPath = 'xl/workbook.xml';
    final workbook = _xml(workbookPath);
    if (workbook == null) {
      throw const ExcelImportException('This is not an Excel .xlsx file.');
    }
    final entry = _all(workbook, 'sheet').where((s) => s.getAttribute('name') == name).firstOrNull;
    if (entry == null) throw ExcelImportException('The file has no "$name" sheet. Use the upload template.');
    final path = _rels(workbookPath)[_relId(entry, 'id')]!;
    final doc = _xml(path)!;

    final sheet = XlsxSheet();
    final date1904 = _all(workbook, 'workbookPr').firstOrNull?.getAttribute('date1904');
    sheet.date1904 = date1904 == '1' || date1904 == 'true';

    final strings = [for (final si in _all(_xml('xl/sharedStrings.xml'), 'si')) _richText(si)];
    final inCellPictures = _inCellPicturePaths();
    final heights = <int, double>{};

    var row = 0;
    for (final rowEl in _all(doc, 'row')) {
      row = int.tryParse(rowEl.getAttribute('r') ?? '') ?? row + 1;
      final height = double.tryParse(rowEl.getAttribute('ht') ?? '');
      if (height != null) heights[row] = height;
      var column = 0;
      for (final c in rowEl.childElements.where((e) => e.name.local == 'c')) {
        final ref = c.getAttribute('r');
        column = ref == null ? column + 1 : _columnIndex(ref);
        final type = c.getAttribute('t');
        final formula = _child(c, 'f')?.innerText ?? '';

        final valueMeta = int.tryParse(c.getAttribute('vm') ?? '');
        if (type == 'e' && valueMeta != null || formula.contains('DISPIMG')) {
          sheet._addPicture(row, column, _photo(inCellPictures[valueMeta]));
          continue;
        }

        final raw = _child(c, 'v')?.innerText ?? '';
        final value = switch (type) {
          's' => strings[int.parse(raw)],
          'inlineStr' => _child(c, 'is') == null ? '' : _richText(_child(c, 'is')!),
          'str' || 'b' || 'e' || 'd' => raw,
          _ => _numberText(raw),
        };
        if (value.isNotEmpty) (sheet.cells[row] ??= {})[column] = value;
      }
    }

    final drawing = _all(doc, 'drawing').firstOrNull;
    final drawingPath = drawing == null ? null : _rels(path)[_relId(drawing, 'id')];
    if (drawingPath != null) {
      final defaultHeight =
          double.tryParse(_all(doc, 'sheetFormatPr').firstOrNull?.getAttribute('defaultRowHeight') ?? '') ?? 15;
      final widths = <(int, int, double)>[
        for (final c in _all(doc, 'col'))
          (
            int.parse(c.getAttribute('min')!),
            int.parse(c.getAttribute('max')!),
            double.tryParse(c.getAttribute('width') ?? '') ?? 8.43,
          ),
      ];
      // Column widths are in characters: about 7px each plus 5px padding,
      // at 0.75pt per pixel.
      double widthOf(int column) {
        final match = widths.where((w) => column >= w.$1 && column <= w.$2).firstOrNull;
        return ((match?.$3 ?? 8.43) * 7 + 5) * 0.75;
      }

      _readFloatingPictures(drawingPath, sheet, (r) => heights[r] ?? defaultHeight, widthOf);
    }
    return sheet;
  }

  void _readFloatingPictures(
    String path,
    XlsxSheet sheet,
    double Function(int row) heightOf,
    double Function(int column) widthOf,
  ) {
    final rels = _rels(path);
    for (final anchor in _all(_xml(path), null)) {
      if (anchor.name.local != 'twoCellAnchor' && anchor.name.local != 'oneCellAnchor') continue;
      final blip = _all(anchor, 'blip').firstOrNull;
      if (blip == null) continue; // a shape or chart, not a picture
      final from = _child(anchor, 'from')!;
      final to = _child(anchor, 'to');
      final ext = _child(anchor, 'ext');
      sheet._addPicture(
        _cellUnder(from, to, ext, 'row', 'cy', heightOf),
        _cellUnder(from, to, ext, 'col', 'cx', widthOf),
        _photo(rels[_relId(blip, 'embed')]),
      );
    }
  }

  /// The 1-based row ([axis] `row`) or column (`col`) a floating picture
  /// belongs to. Normally the one under its middle, since a photo dropped by
  /// hand often starts a little before its cell. A picture much bigger than
  /// the cell was pasted without resizing, which leaves its top-left corner
  /// in the right cell and its middle somewhere unrelated.
  int _cellUnder(
    XmlElement from,
    XmlElement? to,
    XmlElement? ext,
    String axis,
    String extent,
    double Function(int index) sizeOf,
  ) {
    const emuPerPoint = 12700;
    final start = _intOf(from, axis) + 1;
    final offset = _intOf(from, '${axis}Off') / emuPerPoint;
    double span;
    if (to != null) {
      span = _intOf(to, '${axis}Off') / emuPerPoint - offset;
      for (var i = start; i <= _intOf(to, axis); i++) {
        span += sizeOf(i);
      }
    } else {
      span = (int.tryParse(ext?.getAttribute(extent) ?? '') ?? 0) / emuPerPoint;
    }
    if (span > sizeOf(start) * 1.5) return start;
    var index = start;
    var middle = offset + span / 2;
    while (middle > sizeOf(index) && sizeOf(index) > 0) {
      middle -= sizeOf(index);
      index++;
    }
    return index;
  }

  /// Cell `vm` attribute -> picture path, for "Place in Cell" pictures.
  /// Excel stores these as rich values: cell -> value metadata -> rich
  /// value -> image relationship.
  Map<int, String> _inCellPicturePaths() {
    final metadata = _xml('xl/metadata.xml');
    final values = _all(_xml('xl/richData/rdrichvalue.xml'), 'rv').toList();
    const relPath = 'xl/richData/richValueRel.xml';
    final images = [for (final r in _all(_xml(relPath), 'rel')) _relId(r, 'id')];
    if (metadata == null || values.isEmpty || images.isEmpty) return const {};

    final rels = _rels(relPath);
    final structures = [
      for (final s in _all(_xml('xl/richData/rdrichvaluestructure.xml'), 's'))
        [for (final k in _all(s, 'k')) k.getAttribute('n')],
    ];
    final types = [for (final t in _all(metadata, 'metadataType')) t.getAttribute('name')];
    final richType = types.indexOf('XLRICHVALUE') + 1;
    final future = _all(metadata, 'futureMetadata').where((f) => f.getAttribute('name') == 'XLRICHVALUE').firstOrNull;
    final richIndexes = [
      for (final bk in _all(future, 'bk')) int.tryParse(_all(bk, 'rvb').firstOrNull?.getAttribute('i') ?? ''),
    ];

    T? at<T>(List<T?> list, int? i) => i == null || i < 0 || i >= list.length ? null : list[i];

    final result = <int, String>{};
    final records = _all(_all(metadata, 'valueMetadata').firstOrNull, 'bk').toList();
    for (var i = 0; i < records.length; i++) {
      final rc = _all(records[i], 'rc').where((e) => e.getAttribute('t') == '$richType').firstOrNull;
      final rv = at(values, at(richIndexes, int.tryParse(rc?.getAttribute('v') ?? '')));
      if (rv == null) continue;
      final key = at(structures, int.tryParse(rv.getAttribute('s') ?? ''))?.indexOf('_rvRel:LocalImageIdentifier');
      final imageIndex = int.tryParse(at(_all(rv, 'v').toList(), key)?.innerText ?? '');
      final target = rels[at(images, imageIndex)];
      if (target != null) result[i + 1] = target;
    }
    return result;
  }
}

/// Descendants by local name, whatever namespace prefix the writer used;
/// null matches every element.
Iterable<XmlElement> _all(XmlNode? node, String? local) =>
    node?.descendantElements.where((e) => local == null || e.name.local == local) ?? const [];

XmlElement? _child(XmlElement e, String local) => e.childElements.where((c) => c.name.local == local).firstOrNull;

int _intOf(XmlElement e, String local) => int.tryParse(_child(e, local)?.innerText.trim() ?? '') ?? 0;

/// A relationship attribute such as `r:id` or `r:embed`.
String? _relId(XmlElement e, String local) =>
    e.attributes.where((a) => a.name.local == local && a.name.prefix != null).firstOrNull?.value;

/// Joined text runs, leaving out phonetic hints.
String _richText(XmlElement e) => _all(e, 't')
    .where((t) => !t.ancestorElements.any((a) => a.name.local == 'rPh'))
    .map((t) => t.innerText)
    .join();

/// "60.0" and "6E1" -> "60"; anything not a whole number is left alone.
String _numberText(String raw) {
  if (int.tryParse(raw) != null) return raw;
  final n = double.tryParse(raw);
  return n != null && n == n.roundToDouble() && n.abs() < 1e15 ? n.toInt().toString() : raw;
}

int _columnIndex(String ref) {
  var n = 0;
  for (final c in ref.codeUnits) {
    if (c < 65 || c > 90) break;
    n = n * 26 + c - 64;
  }
  return n;
}
