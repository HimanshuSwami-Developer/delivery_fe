import 'dart:typed_data';

import 'package:fastswipe/core/api/api_exception.dart';
import 'package:fastswipe/core/basket_api/repositories/catalog_repository.dart';
import 'package:fastswipe/core/files/file_download_actions.dart';
import 'package:fastswipe/core/files/xlsx_reader.dart';
import 'package:fastswipe/features/basket_admin/cubit/basket_admin_cubit.dart';
import 'package:fastswipe/features/basket_admin/data/category_import.dart';
import 'package:fastswipe/features/basket_admin/data/excel_export.dart';
import 'package:fastswipe/features/basket_admin/data/excel_import.dart';
import 'package:fastswipe/features/basket_admin/data/product_import.dart';
import 'package:fastswipe/features/basket_admin/presentation/admin_ui.dart';
import 'package:fastswipe/features/basket_admin/presentation/basket_admin_style.dart';
import 'package:fastswipe/features/basket_admin/presentation/widgets/admin_common.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_fonts/google_fonts.dart';

const _excelFiles = XTypeGroup(
  label: 'Excel',
  extensions: ['xlsx'],
  mimeTypes: [xlsxMimeType],
  uniformTypeIdentifiers: ['org.openxmlformats.spreadsheetml.sheet'],
);

/// Bulk add from a filled-in upload template: pick the file, see which rows
/// are fine and which need fixing, then import the good ones (photo upload
/// + save, one row at a time).
class ImportExcelModal extends StatefulWidget {
  const ImportExcelModal.products({super.key}) : forProducts = true;
  const ImportExcelModal.categories({super.key}) : forProducts = false;

  /// Products, or categories and subcategories.
  final bool forProducts;

  @override
  State<ImportExcelModal> createState() => _ImportExcelModalState();
}

class _ImportExcelModalState extends State<ImportExcelModal> {
  String? _filename;
  List<ImportTask> _tasks = const [];
  bool _reading = false;
  bool _importing = false;
  bool _stopRequested = false;
  bool _finished = false;
  int _processed = 0;
  int _saved = 0;

  /// What went wrong while saving a row.
  final _failures = <ImportTask, String>{};
  String? _error;

  List<ImportTask> get _ready => [for (final t in _tasks) if (t.isReady) t];

  // Fresh from the server rather than from cubit state, which may be stale
  // or not loaded yet.
  Future<List<ImportTask>> _parse(Uint8List bytes, CatalogRepository catalog) async {
    final (categories, subcategories) = await (catalog.fetchCategories(), catalog.fetchSubcategories()).wait;
    if (!widget.forProducts) {
      return parseCategoryWorkbook(bytes, categories: categories, subcategories: subcategories);
    }
    final (gstRates, products) = await (catalog.fetchGstRates(), catalog.fetchProducts()).wait;
    final rows = parseProductWorkbook(
      bytes,
      categories: categories,
      subcategories: subcategories,
      gstRates: gstRates,
      existingSkus: {for (final p in products) p.sku},
    );
    return [for (final r in rows) r.toTask()];
  }

  Future<void> _chooseFile() async {
    final cubit = context.read<BasketAdminCubit>();
    setState(() => _error = null);
    try {
      final file = await openFile(acceptedTypeGroups: const [_excelFiles]);
      if (!mounted || file == null) return;
      setState(() {
        _reading = true;
        _finished = false;
        _filename = file.name;
        _tasks = const [];
        _failures.clear();
      });
      final tasks = await _parse(await file.readAsBytes(), cubit.api.catalog);
      if (!mounted) return;
      setState(() {
        _tasks = tasks;
        if (tasks.isEmpty) _error = 'Nothing to import. Fill in the sheet from row 2 down.';
      });
    } on ExcelImportException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not open the file or load the catalog. Please try again.');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _import() async {
    final cubit = context.read<BasketAdminCubit>();
    final catalog = cubit.api.catalog;
    setState(() {
      _importing = true;
      _stopRequested = false;
      _processed = 0;
      _saved = 0;
      _error = null;
    });
    for (final task in _ready) {
      if (!mounted || _stopRequested) break;
      try {
        final warning = await task.run(catalog);
        _saved++;
        if (warning != null) _failures[task] = warning;
      } on ApiException catch (e) {
        _failures[task] = e.message;
      }
      _processed++;
      if (mounted) setState(() {});
    }
    if (!cubit.isClosed) widget.forProducts ? cubit.loadProducts() : cubit.loadCategories();
    if (!mounted) return;
    setState(() {
      _importing = false;
      _finished = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<BasketAdminCubit>();
    final ready = _ready;
    final skipped = _tasks.where((t) => t.skipped && t.problems.isEmpty).length;
    final pictures = ready.fold(0, (sum, t) => sum + t.pictureCount);
    final issues = [
      for (final t in _tasks)
        if (t.problems.isNotEmpty) (t, t.problems.join('. ')) else if (_failures[t] case final failure?) (t, failure),
    ];

    return AdminFormModal(
      title: widget.forProducts ? 'Import products from Excel' : 'Import categories from Excel',
      subtitle: widget.forProducts
          ? 'Imported products go live straight away.'
          : 'Adds new categories and subcategories, and updates photos of existing ones.',
      maxWidth: 560,
      loading: _reading || _importing,
      error: _error,
      onCancel: cubit.closeModal,
      onSubmit: _finished ? cubit.closeModal : (ready.isEmpty ? null : _import),
      submitLabel: _finished ? 'Done' : (ready.isEmpty ? 'Import' : 'Import ${_rows(ready.length)}'),
      fields: [
        Row(
          children: [
            AdminButton.secondary(
              label: _filename == null ? 'Choose Excel file' : 'Choose another file',
              icon: Icons.upload_file_rounded,
              onPressed: _reading || _importing ? null : _chooseFile,
            ),
            const SizedBox(width: AdminSpace.sm),
            Expanded(child: _text(_filename ?? 'No file chosen', color: AdminColors.muted, overflow: TextOverflow.ellipsis)),
          ],
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: AdminButton.secondary(
            label: 'Download blank template',
            icon: Icons.download_rounded,
            size: AdminButtonSize.small,
            onPressed: _reading || _importing
                ? null
                : () => downloadAndShareBytes(
                      context,
                      fetch: () => widget.forProducts ? productTemplate(cubit.api.catalog) : categoryTemplate(),
                      filename: widget.forProducts ? 'Product_Upload_Template.xlsx' : 'Category_Upload_Template.xlsx',
                      mimeType: xlsxMimeType,
                    ),
          ),
        ),
        if (_reading) _text('Reading the file…', color: AdminColors.muted),
        if (_importing) ...[
          LinearProgressIndicator(value: ready.isEmpty ? null : _processed / ready.length),
          Row(
            children: [
              Expanded(child: _text('$_processed of ${ready.length} done. Keep this window open.')),
              AdminButton.secondary(
                label: _stopRequested ? 'Stopping…' : 'Stop',
                size: AdminButtonSize.small,
                onPressed: _stopRequested ? null : () => setState(() => _stopRequested = true),
              ),
            ],
          ),
        ] else if (_finished)
          _text(
            '${_rows(_saved)} imported.'
            '${_processed < ready.length ? ' Stopped with ${ready.length - _processed} left.' : ''}',
            color: AdminSurface.success,
          )
        else if (_tasks.isNotEmpty)
          _text('${_rows(ready.length)} ready to import, with $pictures pasted ${pictures == 1 ? 'picture' : 'pictures'}.'),
        if (skipped > 0)
          _text(
            '${_rows(skipped)} skipped: already in the app${widget.forProducts ? ' (same SKU)' : ' with nothing to change'}.',
            color: AdminColors.muted,
          ),
        if (issues.isNotEmpty) ...[
          _text(
            '${issues.length} ${issues.length == 1 ? 'row needs' : 'rows need'} attention. '
            'Correct them in Excel and import the same file again${widget.forProducts ? '; products already added are skipped' : ''}.',
            color: AdminSurface.error,
          ),
          for (final (task, message) in issues) _text('${task.label}: $message', color: AdminColors.muted),
        ],
      ],
    );
  }
}

String _rows(int n) => '$n ${n == 1 ? 'row' : 'rows'}';

Widget _text(String text, {Color color = AdminColors.ink, TextOverflow? overflow}) => Text(
      text,
      overflow: overflow,
      style: GoogleFonts.manrope(fontSize: 12.5, fontWeight: FontWeight.w600, color: color),
    );
