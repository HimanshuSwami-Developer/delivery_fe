import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

/// Fills one of the bundled upload templates (`assets/templates/`) with
/// rows, keeping its styling, dropdowns and instructions — so an exported
/// file is also a valid import file.
class XlsxTemplate {
  XlsxTemplate(Uint8List bytes) : _archive = ZipDecoder().decodeBytes(bytes);

  final Archive _archive;

  /// Replaces everything below the header of [sheetName]. Values may be
  /// String, num, DateTime or null; the look of each cell comes from the
  /// template's first blank row (row 3).
  void setRows(String sheetName, List<List<Object?>> rows) {
    final path = _sheetPath(sheetName);
    final doc = _xml(path);
    final sheetData = doc.descendantElements.firstWhere((e) => e.name.local == 'sheetData');
    final templateRow = sheetData.childElements.firstWhere((r) => r.getAttribute('r') == '3');
    final styles = [for (final c in templateRow.childElements) c.getAttribute('s')];
    final height = templateRow.getAttribute('ht');

    // Row 2 is the sample; blank rows after the data stay for new entries.
    final lastRow = rows.length + 1;
    final kept = sheetData.childElements.where((r) {
      final n = int.parse(r.getAttribute('r')!);
      return n == 1 || (n > lastRow && n > 2);
    }).toList();
    sheetData.children
      ..clear()
      ..add(kept.first);

    for (var i = 0; i < rows.length; i++) {
      final n = i + 2;
      sheetData.children.add(XmlElement(
        XmlName('row'),
        [
          XmlAttribute(XmlName('r'), '$n'),
          if (height != null) ...[XmlAttribute(XmlName('ht'), height), XmlAttribute(XmlName('customHeight'), '1')],
        ],
        [
          for (var c = 0; c < rows[i].length; c++)
            _cell('${_columnName(c + 1)}$n', c < styles.length ? styles[c] : null, rows[i][c]),
        ],
      ));
    }
    sheetData.children.addAll(kept.skip(1));
    // Optional hint about the used range; stale once rows change.
    doc.descendantElements.where((e) => e.name.local == 'dimension').firstOrNull?.remove();

    final bytes = utf8.encode(doc.toXmlString());
    _archive.addFile(ArchiveFile(path, bytes.length, bytes));
  }

  Uint8List encode() => ZipEncoder().encodeBytes(_archive);

  XmlDocument _xml(String path) => XmlDocument.parse(utf8.decode(_archive.findFile(path)!.readBytes()!));

  String _sheetPath(String name) {
    final sheet = _xml('xl/workbook.xml').descendantElements
        .firstWhere((e) => e.name.local == 'sheet' && e.getAttribute('name') == name);
    final id = sheet.attributes.firstWhere((a) => a.name.local == 'id').value;
    final target = _xml('xl/_rels/workbook.xml.rels').descendantElements
        .firstWhere((e) => e.getAttribute('Id') == id)
        .getAttribute('Target')!;
    return target.startsWith('/') ? target.substring(1) : 'xl/$target';
  }

  XmlElement _cell(String ref, String? style, Object? value) {
    final number = switch (value) {
      final num n => n,
      final DateTime d => DateTime.utc(d.year, d.month, d.day).difference(DateTime.utc(1899, 12, 30)).inDays,
      _ => null,
    };
    final text = value is String ? value.replaceAll(_illegalXml, '') : '';
    return XmlElement(
      XmlName('c'),
      [
        XmlAttribute(XmlName('r'), ref),
        if (style != null) XmlAttribute(XmlName('s'), style),
        if (text.isNotEmpty) XmlAttribute(XmlName('t'), 'inlineStr'),
      ],
      [
        if (number != null)
          XmlElement(XmlName('v'), [], [XmlText('$number')])
        else if (text.isNotEmpty)
          XmlElement(XmlName('is'), [], [
            XmlElement(XmlName('t'), [XmlAttribute(XmlName('space', 'xml'), 'preserve')], [XmlText(text)]),
          ]),
      ],
    );
  }

  static final _illegalXml = RegExp('[\u0000-\u0008\u000B\u000C\u000E-\u001F]');

  static String _columnName(int n) {
    var name = '';
    for (; n > 0; n = (n - 1) ~/ 26) {
      name = String.fromCharCode(65 + (n - 1) % 26) + name;
    }
    return name;
  }
}
