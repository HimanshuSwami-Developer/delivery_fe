import 'package:fastswipe/core/api/api_exception.dart';
import 'package:fastswipe/core/basket_api/models/catalog_models.dart';
import 'package:fastswipe/features/basket_admin/cubit/basket_admin_cubit.dart';
import 'package:fastswipe/features/basket_admin/presentation/admin_ui.dart';
import 'package:fastswipe/features/basket_admin/presentation/basket_admin_style.dart';
import 'package:fastswipe/features/basket_admin/presentation/widgets/admin_common.dart';
import 'package:fastswipe/features/basket_admin/presentation/widgets/admin_gallery_picker.dart';
import 'package:fastswipe/features/basket_admin/presentation/widgets/admin_image_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_fonts/google_fonts.dart';

/// Add/edit product — [BasketAdminState.currentProduct] (set by
/// `goProductNew`, read once at `initState`) says which mode: null seeds a
/// blank draft and calls `createProduct`, non-null seeds every field from
/// that product and calls `updateProduct`. Every field here is a real,
/// editable control bound to [ProductWriteSerializer]'s shape — this used
/// to be a static mock of "Aashirvaad Shudh Chakki Atta" where every row's
/// "open" action landed on the same prefilled draft and "Save" just
/// navigated back without persisting anything.
class AdminProductNewView extends StatefulWidget {
  const AdminProductNewView({super.key});

  @override
  State<AdminProductNewView> createState() => _AdminProductNewViewState();
}

class _AdminProductNewViewState extends State<AdminProductNewView> {
  late final ApiProduct? _editing = context.read<BasketAdminCubit>().state.currentProduct;

  late final _name = TextEditingController(text: _editing?.name ?? '');
  late final _brand = TextEditingController(text: _editing?.brand ?? '');
  late final _pack = TextEditingController(text: _editing?.pack ?? '');
  late final _sku = TextEditingController(text: _editing?.sku ?? '');
  late final _hsnCode = TextEditingController(text: _editing?.hsnCode ?? '');
  late final _description = TextEditingController(text: _editing?.description ?? '');
  late final _bestBefore = TextEditingController(text: _editing?.bestBefore ?? '');
  late DateTime? _expiryDate = _editing?.expiryDate;
  late final _mrp = TextEditingController(text: _editing == null ? '' : '${_editing.mrp}');
  late final _price = TextEditingController(text: _editing == null ? '' : '${_editing.price}');
  late final _costPrice = TextEditingController();
  late final _initialStock = TextEditingController();
  late String _mainImageUrl = _editing?.mainImageUrl ?? '';

  int? _categoryId;
  bool _categoryInitialized = false;
  int? _subcategoryId;
  bool _subcategoryInitialized = false;
  /// Selected admin-defined GST rate (see the GST reports screen).
  late int? _gstRateId = _editing?.gstRateId;
  bool _gstRateInitialized = false;
  late bool _outOfStock = _editing?.isOutOfStock ?? false;

  bool _loading = false;
  String? _error;

  /// Whether the fields missing from the products list have been filled in.
  /// Saving before that would overwrite them with blanks.
  late bool _detailLoaded = _editing == null;

  /// Gallery photos beyond the main image — [_editing] comes from the
  /// products list (`ProductListSerializer`, no `images`), so on edit
  /// [_loadDetail] fetches the full product to seed this and [_initialGalleryIds]
  /// (the latter is what `_submit` diffs against to know which existing
  /// `ProductImage` rows were removed).
  List<GalleryImage> _gallery = [];
  List<int> _initialGalleryIds = [];

  @override
  void initState() {
    super.initState();
    _loadDetail();
  }

  Future<void> _loadDetail() async {
    final editing = _editing;
    if (editing == null) return;
    try {
      final full = await context.read<BasketAdminCubit>().api.catalog.fetchProduct(editing.id);
      if (!mounted) return;
      // Leaves alone anything typed while this was loading.
      void fill(TextEditingController field, String value) {
        if (field.text.isEmpty) field.text = value;
      }

      setState(() {
        fill(_description, full.description ?? '');
        fill(_hsnCode, full.hsnCode ?? '');
        fill(_costPrice, full.costPrice?.toString() ?? '');
        _gallery = [for (final img in full.images) (id: img.id, url: img.imageUrl), ..._gallery];
        _initialGalleryIds = [for (final img in full.images) img.id];
        _detailLoaded = true;
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = 'Could not load this product\'s details: ${e.message}');
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _brand.dispose();
    _pack.dispose();
    _sku.dispose();
    _hsnCode.dispose();
    _description.dispose();
    _bestBefore.dispose();
    _mrp.dispose();
    _price.dispose();
    _costPrice.dispose();
    _initialStock.dispose();
    super.dispose();
  }

  void _retryDetail() {
    setState(() => _error = null);
    _loadDetail();
  }

  Future<void> _submit(BasketAdminCubit cubit) async {
    final name = _name.text.trim();
    final pack = _pack.text.trim();
    final sku = _sku.text.trim();
    final mrp = int.tryParse(_mrp.text.trim());
    final price = int.tryParse(_price.text.trim());
    if (name.isEmpty || pack.isEmpty || sku.isEmpty || _categoryId == null || mrp == null || price == null) {
      setState(() => _error = 'Name, category, pack, SKU, MRP and price are all required.');
      return;
    }
    if (_gstRateId == null) {
      setState(() => _error = 'Pick a GST rate (create one under GST reports if none exist).');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = {
        'name': name,
        'brand': _brand.text.trim(),
        'category': _categoryId,
        'subcategory': _subcategoryId,
        'pack': pack,
        'sku': sku,
        'hsn_code': _hsnCode.text.trim(),
        'description': _description.text.trim(),
        'mrp': mrp,
        'price': price,
        'cost_price': int.tryParse(_costPrice.text.trim()),
        'gst_rate': _gstRateId,
        'is_out_of_stock': _outOfStock,
        'main_image_url': _mainImageUrl,
        'best_before': _bestBefore.text.trim(),
        'expiry_date': _expiryDate == null ? null : _isoDate(_expiryDate!),
        // Only meaningful at creation — the backend ignores it on update,
        // since editing stock afterward goes through the Inventory screen.
        if (_editing == null) 'initial_stock': int.tryParse(_initialStock.text.trim()) ?? 0,
      };
      final product = _editing == null
          ? await cubit.createProduct(data)
          : await cubit.updateProduct(_editing.id, data);

      final keptIds = {for (final g in _gallery) if (g.id != null) g.id!};
      for (final removedId in _initialGalleryIds.where((id) => !keptIds.contains(id))) {
        await cubit.api.catalog.deleteProductImage(removedId);
      }
      for (var i = 0; i < _gallery.length; i++) {
        if (_gallery[i].id == null) {
          await cubit.api.catalog.addProductImage(product.id, _gallery[i].url, order: i);
        }
      }

      if (mounted) cubit.goProducts();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<BasketAdminCubit>();
    final categories = context.select((BasketAdminCubit c) => c.state.apiCategories);
    final subcategories = context.select((BasketAdminCubit c) => c.state.apiSubcategories);
    final gstRates = context.select((BasketAdminCubit c) => c.state.gstRates);

    // New products default to the 5% rate (or the first one). An existing
    // product keeps its own rate, or the one equal to its fixed GST slab;
    // with no equal rate it's left for the admin to pick, never changed
    // silently.
    if (!_gstRateInitialized && gstRates.isNotEmpty) {
      if (_gstRateId == null || !gstRates.any((r) => r.id == _gstRateId)) {
        final editing = _editing;
        if (editing == null) {
          final five = gstRates.where((r) => (r.totalPct - 5).abs() < 0.001);
          _gstRateId = (five.isNotEmpty ? five.first : gstRates.first).id;
        } else {
          _gstRateId = gstRates
              .where((r) => (r.cgstPct - editing.cgstPct).abs() < 0.001 && (r.sgstPct - editing.sgstPct).abs() < 0.001)
              .firstOrNull
              ?.id;
        }
      }
      _gstRateInitialized = true;
    }
    ApiGstRate? selectedRate;
    for (final r in gstRates) {
      if (r.id == _gstRateId) selectedRate = r;
    }

    if (!_categoryInitialized && categories.isNotEmpty) {
      _categoryId = _editing?.categoryId ?? categories.first.id;
      _categoryInitialized = true;
    }

    final categorySubcategories = [for (final s in subcategories) if (s.categoryId == _categoryId) s];

    // Waits for [_editing]'s own subcategory to actually show up in
    // [categorySubcategories] before seeding the dropdown's value with it —
    // assigning it one frame early (before `apiSubcategories` has loaded)
    // would hand `AdminEditDropdown` a value absent from its `items`, which
    // trips Flutter's DropdownButton assertion.
    if (!_subcategoryInitialized && _categoryInitialized) {
      final wanted = _editing?.subcategoryId;
      if (wanted == null || categorySubcategories.any((s) => s.id == wanted)) {
        _subcategoryId = wanted;
        _subcategoryInitialized = true;
      }
    }

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AdminButton(label: '← All products', variant: AdminButtonVariant.text, size: AdminButtonSize.small, onPressed: cubit.goProducts),
          const SizedBox(height: AdminSpace.sm),
          Text(
            _editing == null ? 'Add product' : 'Edit ${_editing.name}',
            style: GoogleFonts.manrope(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: -0.4),
          ),
          const SizedBox(height: AdminSpace.section),
          LayoutBuilder(builder: (context, constraints) {
            final narrow = constraints.maxWidth < 900;

            final left = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(AdminSpace.card),
                  decoration: adminCard(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const AdminSectionTitle('Product details'),
                      const SizedBox(height: AdminSpace.md),
                      AdminEditField(label: 'Product name', controller: _name, hint: 'Enter product name (e.g. Aashirvaad Atta)'),
                      const SizedBox(height: AdminSpace.md),
                      Row(
                        children: [
                          Expanded(child: AdminEditField(label: 'Brand', controller: _brand, hint: 'Enter brand (e.g. Aashirvaad)')),
                          const SizedBox(width: AdminSpace.sm),
                          Expanded(
                            child: categories.isEmpty
                                ? const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('Loading categories…'))
                                : AdminEditDropdown<int>(
                                    label: 'Category',
                                    value: _categoryId,
                                    items: [for (final c in categories) c.id],
                                    itemLabel: (id) => categories.firstWhere((c) => c.id == id).name,
                                    // Whatever subcategory was picked belonged to the old
                                    // category and won't be a valid item once the list is
                                    // refiltered, so it resets to "None" rather than
                                    // silently keeping a mismatched id.
                                    onChanged: (v) => setState(() {
                                      _categoryId = v;
                                      _subcategoryId = null;
                                    }),
                                  ),
                          ),
                        ],
                      ),
                      const SizedBox(height: AdminSpace.md),
                      AdminEditDropdown<int?>(
                        label: 'Subcategory (optional)',
                        value: _subcategoryId,
                        items: [null, for (final s in categorySubcategories) s.id],
                        itemLabel: (id) => id == null ? 'None' : categorySubcategories.firstWhere((s) => s.id == id).name,
                        onChanged: (v) => setState(() => _subcategoryId = v),
                      ),
                      const SizedBox(height: AdminSpace.md),
                      Row(
                        children: [
                          Expanded(child: AdminEditField(label: 'Pack size', controller: _pack, hint: 'Enter pack size (e.g. 5 kg)')),
                          const SizedBox(width: AdminSpace.sm),
                          Expanded(child: AdminEditField(label: 'SKU code', controller: _sku, hint: 'Enter SKU code (e.g. SKU-1042)')),
                        ],
                      ),
                      const SizedBox(height: AdminSpace.md),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: AdminEditField(
                              label: 'Best before (opt.)',
                              controller: _bestBefore,
                              hint: 'e.g. 6 months from packaging',
                            ),
                          ),
                          const SizedBox(width: AdminSpace.sm),
                          Expanded(
                            child: _ExpiryDateField(
                              value: _expiryDate,
                              onChanged: (d) => setState(() => _expiryDate = d),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: AdminSpace.md),
                      AdminEditField(
                        label: 'Description',
                        controller: _description,
                        hint: 'Enter product description (e.g. 100% whole wheat atta)',
                        maxLines: 3,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AdminSpace.section),
                Container(
                  padding: const EdgeInsets.all(AdminSpace.card),
                  decoration: adminCard(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const AdminSectionTitle('Pricing & tax'),
                      const SizedBox(height: AdminSpace.md),
                      AdminResponsiveGrid(
                        minTileWidth: 130,
                        spacing: AdminSpace.sm,
                        runSpacing: AdminSpace.md,
                        children: [
                          AdminEditField(label: 'MRP', controller: _mrp, keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
                          AdminEditField(label: 'Selling price (before GST)', controller: _price, keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
                          AdminEditField(label: 'Cost price (opt.)', controller: _costPrice, keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
                          AdminEditField(label: 'HSN code', controller: _hsnCode, hint: 'Enter HSN code (e.g. 1101)'),
                        ],
                      ),
                      const SizedBox(height: AdminSpace.md),
                      Text('GST rate', style: GoogleFonts.manrope(fontSize: 12, fontWeight: FontWeight.w700)),
                      const SizedBox(height: AdminSpace.xs),
                      if (gstRates.isEmpty)
                        Text('No GST rates yet — create one under GST reports.',
                            style: GoogleFonts.manrope(fontSize: 12, fontWeight: FontWeight.w600, color: AdminColors.muted))
                      else
                        Wrap(
                          spacing: AdminSpace.xs,
                          runSpacing: AdminSpace.xs,
                          children: [
                            for (final r in gstRates)
                              AdminPillButton(
                                label: '${r.name} (${gstPctLabel(r.cgstPct)}+${gstPctLabel(r.sgstPct)})',
                                selected: _gstRateId == r.id,
                                onTap: () => setState(() => _gstRateId = r.id),
                              ),
                          ],
                        ),
                      const SizedBox(height: AdminSpace.md),
                      ListenableBuilder(
                        listenable: _price,
                        builder: (_, _) => _PriceBreakdown(price: int.tryParse(_price.text.trim()), rate: selectedRate),
                      ),
                    ],
                  ),
                ),
              ],
            );

            final right = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(AdminSpace.card),
                  decoration: adminCard(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Image', style: GoogleFonts.manrope(fontSize: 14, fontWeight: FontWeight.w800)),
                      const SizedBox(height: AdminSpace.md),
                      AdminImagePicker(
                        label: 'Main image',
                        imageUrl: _mainImageUrl,
                        onChanged: (url) => setState(() => _mainImageUrl = url),
                      ),
                      const SizedBox(height: AdminSpace.md),
                      AdminGalleryPicker(
                        images: _gallery,
                        onChanged: (v) => setState(() => _gallery = v),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AdminSpace.section),
                Container(
                  padding: const EdgeInsets.all(AdminSpace.card),
                  decoration: adminCard(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Availability', style: GoogleFonts.manrope(fontSize: 14, fontWeight: FontWeight.w800)),
                      const SizedBox(height: AdminSpace.sm),
                      InkWell(
                        onTap: () => setState(() => _outOfStock = !_outOfStock),
                        child: Row(
                          children: [
                            AdminToggle(on: !_outOfStock, onTap: () => setState(() => _outOfStock = !_outOfStock)),
                            const SizedBox(width: AdminSpace.xs),
                            Text(
                              _outOfStock ? 'Out of stock' : 'In stock',
                              style: GoogleFonts.manrope(fontSize: 12.5, fontWeight: FontWeight.w700, color: AdminColors.ink),
                            ),
                          ],
                        ),
                      ),
                      if (_editing == null) ...[
                        const SizedBox(height: AdminSpace.md),
                        AdminEditField(
                          label: 'Initial quantity',
                          controller: _initialStock,
                          hint: '0',
                          keyboardType: TextInputType.number,
                          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        ),
                        const SizedBox(height: AdminSpace.xs),
                        Text(
                          'Sets the Inventory on-hand count right away — leave blank to start at 0. '
                          'Later restocks are managed from the Inventory page.',
                          style: GoogleFonts.manrope(fontSize: 11, fontWeight: FontWeight.w500, height: 1.5, color: AdminColors.faint),
                        ),
                      ] else ...[
                        const SizedBox(height: AdminSpace.xs),
                        Text(
                          'Stock levels are managed on the Inventory page.',
                          style: GoogleFonts.manrope(fontSize: 11, fontWeight: FontWeight.w500, height: 1.5, color: AdminColors.faint),
                        ),
                      ],
                    ],
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: AdminSpace.md),
                  Text(_error!, style: GoogleFonts.manrope(fontSize: 12, fontWeight: FontWeight.w600, color: AdminSurface.error)),
                ],
                const SizedBox(height: AdminSpace.md),
                AdminButton(
                  label: !_detailLoaded && _error != null ? 'Try again' : (_editing == null ? 'Save product' : 'Save changes'),
                  size: AdminButtonSize.large,
                  expand: true,
                  loading: _loading || (!_detailLoaded && _error == null),
                  onPressed: _loading ? null : (_detailLoaded ? () => _submit(cubit) : _retryDetail),
                ),
              ],
            );

            if (narrow) {
              return Column(children: [left, const SizedBox(height: AdminSpace.section), right]);
            }
            // Plain Row, not `IntrinsicHeight` — `left` contains
            // `AdminResponsiveGrid`, which uses `LayoutBuilder` internally,
            // and `IntrinsicHeight` can't compute intrinsic dimensions
            // through a `LayoutBuilder` (throws "RenderBox was not laid
            // out"). `CrossAxisAlignment.start` never stretched the columns
            // to match heights anyway, so nothing is lost by dropping it.
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 160, child: left),
                const SizedBox(width: AdminSpace.section),
                Expanded(flex: 100, child: right),
              ],
            );
          }),
        ],
      ),
    );
  }
}

String _isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Tap-to-pick expiry date in the same shape as [AdminEditField], with a
/// clear button so an expiry can be removed again. Shows "Expired" in red
/// once the picked date is in the past.
class _ExpiryDateField extends StatelessWidget {
  const _ExpiryDateField({required this.value, required this.onChanged});

  final DateTime? value;
  final ValueChanged<DateTime?> onChanged;

  Future<void> _pick(BuildContext context) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: value ?? now,
      firstDate: DateTime(now.year - 2),
      lastDate: DateTime(now.year + 10),
      helpText: 'Expiry date',
    );
    if (picked != null) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final v = value;
    final today = DateUtils.dateOnly(DateTime.now());
    final expired = v != null && DateUtils.dateOnly(v).isBefore(today);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const AdminFieldLabel('Expiry date (opt.)'),
        InkWell(
          onTap: () => _pick(context),
          borderRadius: BorderRadius.circular(AdminRadius.md),
          child: InputDecorator(
            decoration: adminInputDecoration(hintText: 'Pick a date').copyWith(
              suffixIcon: v == null
                  ? const Icon(Icons.calendar_today_outlined, size: 18)
                  : IconButton(
                      tooltip: 'Clear expiry date',
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => onChanged(null),
                    ),
            ),
            isEmpty: v == null,
            child: v == null
                ? null
                : Text(
                    expired ? '${_isoDate(v)} · Expired' : _isoDate(v),
                    style: adminInputText().copyWith(color: expired ? AdminSurface.error : AdminColors.ink),
                  ),
          ),
        ),
      ],
    );
  }
}

/// Live "selling price + CGST + SGST = customer price" preview, mirroring
/// the server's `Product.selling_price` so the admin sees exactly what the
/// app will show.
class _PriceBreakdown extends StatelessWidget {
  const _PriceBreakdown({required this.price, required this.rate});

  final int? price;
  final ApiGstRate? rate;

  @override
  Widget build(BuildContext context) {
    final p = price;
    final r = rate;
    if (p == null || r == null) {
      return Text('Enter a selling price and pick a GST rate to see the customer price.',
          style: GoogleFonts.manrope(fontSize: 11.5, fontWeight: FontWeight.w500, color: AdminColors.muted));
    }
    final cgst = p * r.cgstPct / 100;
    final sgst = p * r.sgstPct / 100;
    final customer = sellingPriceFor(p, r.totalPct);
    TextStyle style([FontWeight w = FontWeight.w600]) => GoogleFonts.manrope(fontSize: 12.5, fontWeight: w);
    Widget line(String label, String value, {bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            children: [
              Expanded(child: Text(label, style: style(bold ? FontWeight.w800 : FontWeight.w600))),
              Text(value, style: style(bold ? FontWeight.w800 : FontWeight.w600)),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.all(AdminSpace.sm),
      decoration: BoxDecoration(
        color: AdminSurface.subtle,
        border: Border.all(color: AdminSurface.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          line('Selling price', '₹$p.00'),
          line('CGST ${gstPctLabel(r.cgstPct)}%', '₹${cgst.toStringAsFixed(2)}'),
          line('SGST ${gstPctLabel(r.sgstPct)}%', '₹${sgst.toStringAsFixed(2)}'),
          const Divider(height: 12),
          line('Price shown in app', '₹$customer', bold: true),
        ],
      ),
    );
  }
}
