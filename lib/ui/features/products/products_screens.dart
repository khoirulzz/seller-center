import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/widgets/ns_product_image.dart';
import '../../../core/widgets/ns_form_exit_guard.dart';
import '../../../core/widgets/ns_widgets.dart';
import '../../../core/errors/ns_error_mapper.dart';
import '../../../core/errors/api_exception.dart';
import '../../../core/theme/ns_colors.dart';
import 'product_variant_dialog.dart';
import 'variant_group_dialog.dart';
import '../../../domain/models/variant_matrix.dart';
import 'photo_review_screen.dart';

import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/config/app_config.dart';
import '../../../core/config/formatters.dart';
import '../../../core/config/slug_utils.dart';
import '../../../core/config/status_dictionary.dart';
import '../../../domain/models/seller_models.dart';
import '../../state/seller_app_state.dart';

class ProductsAndInventoryScreen extends StatefulWidget {
  const ProductsAndInventoryScreen({
    super.key,
    required this.appState,
    required this.initialSubTab,
  });
  final SellerAppState appState;
  final String initialSubTab;
  @override
  State<ProductsAndInventoryScreen> createState() =>
      _ProductsAndInventoryScreenState();
}

class _ProductsAndInventoryScreenState
    extends State<ProductsAndInventoryScreen> {
  String? store;
  int revision = -1;
  late String tab;
  String query = '', status = 'all', filterCategory = '';
  int page = 1, ledgerPage = 1;
  final stockPages = <String,int>{};
  final search = TextEditingController();
  Timer? searchDebounce;
  bool lowStock = false, catalogActionPending = false;
  Future<ProductPage>? products;
  Future<InventoryPage>? ledger;
  void applySearch(String value) {
    searchDebounce?.cancel();
    if (!mounted) return;
    setState(() {
      query = value.trim();
      page = 1;
      ledgerPage = 1;
      stockPages.clear();
      load();
    });
  }

  void load() {
    if (store != widget.appState.activeStore?.id) { page = 1; ledgerPage = 1; filterCategory = ''; stockPages.clear(); }
    store = widget.appState.activeStore?.id;
    revision = widget.appState.storeDataRevision;
    products =
        store == null ? null : widget.appState.repository.fetchProductPage(store!, page: page, query: query, category: filterCategory, status: tab == 'catalog' ? status : 'all', stock: tab == 'stock' && lowStock ? 'low' : 'all');
    ledger = store == null || tab != 'stock'
        ? null
        : widget.appState.repository.fetchInventoryPage(store!, page: ledgerPage, query: query);
  }

  @override
  void initState() {
    super.initState();
    tab = widget.initialSubTab == 'stock' ? 'stock' : 'catalog';
    load();
    widget.appState.addListener(changed);
  }

  void changed() {
    if (store != widget.appState.activeStore?.id ||
        revision != widget.appState.storeDataRevision) {
      setState(() { stockPages.clear(); load(); });
    }
  }

  @override
  void didUpdateWidget(covariant ProductsAndInventoryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialSubTab != widget.initialSubTab) {
      setState(() {
        tab = widget.initialSubTab == 'stock' ? 'stock' : 'catalog';
        load();
      });
    }
  }

  @override
  void dispose() {
    searchDebounce?.cancel();
    search.dispose();
    widget.appState.removeListener(changed);
    super.dispose();
  }

  List<ProductVariant> stockRows(Product product, int threshold) {
    final rows = product.variants.where((v) => !lowStock || (v.status == 'active' && v.availableStock <= threshold)).toList();
    final q = query.toLowerCase();
    return q.isEmpty || product.name.toLowerCase().contains(q)
        ? rows
        : rows.where((v) => v.sku.toLowerCase().contains(q) || v.optionLabel.toLowerCase().contains(q)).toList();
  }

  bool sameCatalogContext(String? confirmedStore, String? confirmedUser) =>
      mounted &&
      confirmedStore != null &&
      confirmedUser != null &&
      widget.appState.activeStore?.id == confirmedStore &&
      widget.appState.user?.id == confirmedUser;

  bool canChangeCatalog(String? confirmedStore, String? confirmedUser) =>
      sameCatalogContext(confirmedStore, confirmedUser) &&
      widget.appState.activeRole.canManageCatalog &&
      !widget.appState.isOffline;

  Future<void> archive(Product product) async {
    final id = store, user = widget.appState.user?.id;
    if (catalogActionPending || !canChangeCatalog(id, user)) return;
    setState(() => catalogActionPending = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Arsipkan produk?'),
          content: Text(
            '${product.name} tidak akan tampil di toko. Pesanan yang sudah dibuat tetap tersimpan.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Kembali'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Arsipkan'),
            ),
          ],
        ),
      );
      if (confirmed != true || !canChangeCatalog(id, user)) return;
      await widget.appState.repository.archiveProduct(
        storeId: id!,
        productId: product.id,
        role: widget.appState.activeRole,
      );
      if (sameCatalogContext(id, user)) {
        widget.appState.notifyStoreDataMutated();
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Produk diarsipkan.')));
      }
    } catch (e) {
      if (sameCatalogContext(id, user)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(NsErrorMapper.toUserMessage(e))),
        );
        setState(load);
      }
    } finally {
      if (mounted) setState(() => catalogActionPending = false);
    }
  }

  Future<void> adjust(Product p, ProductVariant v) async {
    final id = store, user = widget.appState.user?.id;
    if (catalogActionPending || !canChangeCatalog(id, user)) return;
    setState(() => catalogActionPending = true);
    try {
      final amount = await showDialog<int>(
        context: context,
        builder: (_) => StockAmountDialog(product: p, variant: v),
      );
      if (amount == null || !canChangeCatalog(id, user)) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Simpan perubahan stok?'),
          content: Text(
            'Stok ${v.sku}: ${v.stockQty} → $amount. Pastikan jumlah terbaru benar.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Kembali'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Simpan stok'),
            ),
          ],
        ),
      );
      if (confirmed != true || !canChangeCatalog(id, user)) return;
      await widget.appState.repository.adjustVariantStock(
        storeId: id!,
        productId: p.id,
        variantSku: v.sku,
        expectedOldStockQty: v.stockQty,
        newStockQty: amount,
        reason: 'Penyesuaian stok manual',
        role: widget.appState.activeRole,
      );
      if (sameCatalogContext(id, user)) {
        widget.appState.notifyStoreDataMutated();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Stok diperbarui.')),
        );
      }
    } catch (e) {
      if (sameCatalogContext(id, user)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(NsErrorMapper.toUserMessage(e))),
        );
        setState(load);
      }
    } finally {
      if (mounted) setState(() => catalogActionPending = false);
    }
  }

  @override
  Widget build(BuildContext context) => RefreshIndicator(
        onRefresh: () async {
          setState(load);
          await Future.wait([
            if (products != null) products!.then<void>((_) {}).catchError((_) {}),
            if (ledger != null) ledger!.then<void>((_) {}).catchError((_) {}),
          ]);
        },
        child: ListView(
          key: const PageStorageKey('products'),
          physics: const AlwaysScrollableScrollPhysics(),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Produk & stok',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                if (widget.appState.activeRole.canManageCatalog)
                  FilledButton.icon(
                    onPressed: () => context.push('/produk/editor'),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Tambah'),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'catalog', label: Text('Katalog')),
                ButtonSegment(value: 'stock', label: Text('Stok & riwayat')),
              ],
              selected: {tab},
              onSelectionChanged: (value) => setState(() {
                tab = value.first;
                page = 1;
                ledgerPage = 1;
                stockPages.clear();
                load();
              }),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: search,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: 'Cari produk atau SKU',
                suffixIcon: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: search,
                  builder: (_, value, __) => value.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          tooltip: 'Hapus pencarian produk',
                          icon: const Icon(Icons.close),
                          onPressed: () {
                            search.clear();
                            applySearch('');
                          },
                        ),
                ),
              ),
              onChanged: (v) {
                searchDebounce?.cancel();
                searchDebounce = Timer(const Duration(milliseconds: 300), () {
                  applySearch(v);
                });
              },
              onSubmitted: applySearch,
            ),
            const SizedBox(height: 12),
            if (tab == 'catalog') ...[
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final s in ['all', 'active', 'draft', 'archived'])
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(
                            s == 'all' ? 'Semua' : NsStatusDictionary.label(s),
                          ),
                          selected: status == s,
                          onSelected: (_) => setState(() { status = s; page = 1; load(); }),
                        ),
                      ),
                  ],
                ),
              ),
            ] else
              SwitchListTile.adaptive(
                title: const Text('Hanya stok menipis'),
                value: lowStock,
                contentPadding: EdgeInsets.zero,
                onChanged: (v) => setState(() { lowStock = v; page = 1; stockPages.clear(); load(); }),
              ),
            FutureBuilder<ProductPage>(
              future: products,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done)
                  return const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  );
                if (snap.hasError)
                  return ListTile(
                    title: const Text('Produk belum dapat dimuat.'),
                    subtitle: Text(NsErrorMapper.toUserMessage(snap.error!)),
                    trailing: IconButton(
                      icon: const Icon(Icons.refresh),
                      tooltip: 'Coba muat produk lagi',
                      onPressed: () => setState(load),
                    ),
                  );
                final result = snap.data ?? const ProductPage(products: []);
                final items = result.products;
                final categories = <String>{...result.categories, if (filterCategory.isNotEmpty) filterCategory}.toList();
                final filter = DropdownButtonFormField<String>(
                  key: ValueKey(filterCategory),
                  initialValue: filterCategory,
                  decoration: const InputDecoration(labelText: 'Kategori'),
                  isExpanded: true,
                  items: [const DropdownMenuItem(value: '', child: Text('Semua kategori')),
                    for (final key in categories) DropdownMenuItem(value: key, child: Text(key, overflow: TextOverflow.ellipsis))],
                  onChanged: (value) => setState(() { filterCategory = value ?? ''; page = 1; stockPages.clear(); load(); }),
                );
                if (items.isEmpty)
                  return Column(children: [filter, NsEmptyState(
                    iconName: 'box',
                    title: query.isEmpty
                        ? 'Belum ada produk pada pilihan ini'
                        : 'Produk tidak ditemukan',
                    description: query.isEmpty
                        ? 'Tambahkan produk, foto, dan stok agar pembeli dapat memilih barangmu.'
                        : 'Coba nama atau SKU lain, atau ubah filter status.',
                    actionLabel: widget.appState.activeRole.canManageCatalog &&
                            query.isEmpty
                        ? 'Tambah produk'
                        : null,
                    onAction: () => context.push('/produk/editor'),
                  ), if (page > 1) TextButton(onPressed: () => setState(() { page--; load(); }), child: const Text('Halaman sebelumnya'))]);
                return Column(
                  children: [
                    filter,
                    if (tab == 'stock' && lowStock) Text('Batas stok menipis: ${result.lowStockThreshold}'),
                    for (final p in items) ...[
                      if (tab == 'catalog')
                        ListTile(
                          contentPadding:
                              const EdgeInsets.symmetric(vertical: 6),
                          leading: SizedBox(
                            width: 64,
                            height: 72,
                            child: NsProductImage(
                              repository: widget.appState.repository,
                              url: p.primaryImageUrl,
                              label: p.name,
                            ),
                          ),
                          title: Text(
                            p.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${NsFormatters.rupiah(p.effectiveCatalogPriceIdr)}\n${NsStatusDictionary.label(p.status)} • ${p.totalAvailableStock} tersedia',
                          ),
                          trailing: PopupMenuButton<String>(
                            tooltip: 'Opsi produk',
                            onSelected: (action) {
                              if (action == 'edit')
                                context.push(
                                  Uri(path:'/produk/editor', queryParameters:{'id':p.id,'q':p.variants.firstOrNull?.sku ?? p.name}).toString(),
                                );
                              if (action == 'archive') archive(p);
                            },
                            itemBuilder: (_) => [
                              const PopupMenuItem(
                                value: 'edit',
                                child: Text('Lihat / edit'),
                              ),
                              if (widget.appState.activeRole.canManageCatalog &&
                                  p.status != 'archived' &&
                                  !catalogActionPending &&
                                  !widget.appState.isOffline)
                                const PopupMenuItem(
                                  value: 'archive',
                                  child: Text('Arsipkan'),
                                ),
                            ],
                          ),
                          onTap: () => context.push(
                            Uri(path:'/produk/editor', queryParameters:{'id':p.id,'q':p.variants.firstOrNull?.sku ?? p.name}).toString(),
                          ),
                        )
                      else ...[
                        ListTile(
                          title: Text(p.name),
                          subtitle: Text(
                            'Tersedia ${p.totalAvailableStock} • Dipesan ${p.totalReservedStock}',
                          ),
                        ),
                        for (final v in stockRows(p, result.lowStockThreshold).skip((stockPages[p.id] ?? 0) * 20).take(20))
                          ListTile(
                            contentPadding: const EdgeInsets.only(left: 22),
                            title: Text('${v.optionLabel} • ${v.sku}'),
                            subtitle: Text(
                              'Total ${v.stockQty} • Dipesan ${v.reservedQty}',
                            ),
                            trailing: TextButton(
                              onPressed:
                                  widget.appState.activeRole.canManageCatalog &&
                                      !catalogActionPending &&
                                      !widget.appState.isOffline
                                      ? () => adjust(p, v)
                                      : null,
                              child: Text('${v.availableStock} tersedia'),
                            ),
                          ),
                        if (stockRows(p, result.lowStockThreshold).length > 20)
                          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                            IconButton(tooltip:'SKU sebelumnya', onPressed: (stockPages[p.id] ?? 0) == 0 ? null : () => setState(() => stockPages[p.id] = (stockPages[p.id] ?? 0) - 1), icon:const Icon(Icons.chevron_left)),
                            Text('${(stockPages[p.id] ?? 0) + 1} / ${(stockRows(p, result.lowStockThreshold).length / 20).ceil()} SKU'),
                            IconButton(tooltip:'SKU berikutnya', onPressed: ((stockPages[p.id] ?? 0) + 1) * 20 >= stockRows(p, result.lowStockThreshold).length ? null : () => setState(() => stockPages[p.id] = (stockPages[p.id] ?? 0) + 1), icon:const Icon(Icons.chevron_right)),
                          ]),
                      ],
                      const Divider(height: 1),
                    ],
                    Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      IconButton(tooltip: 'Sebelumnya', onPressed: page == 1 ? null : () => setState(() { page--; load(); }), icon: const Icon(Icons.chevron_left)),
                      Text('Halaman $page'),
                      IconButton(tooltip: 'Selanjutnya', onPressed: !result.hasMore ? null : () => setState(() { page++; load(); }), icon: const Icon(Icons.chevron_right)),
                    ]),
                  ],
                );
              },
            ),
            if (tab == 'stock') ...[
              const SizedBox(height: 24),
              Text('Riwayat stok',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 12),
              Container(
                key: const Key('inventory-history-card'),
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16, vertical: 8),
                decoration: BoxDecoration(
                  color: NsColors.surfaceCard,
                  border: Border.all(color: NsColors.borderDefault),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: FutureBuilder<InventoryPage>(
                  future: ledger,
                  builder: (context, snap) {
                    if (snap.connectionState != ConnectionState.done)
                      return const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator()),
                      );
                    if (snap.hasError)
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Riwayat belum dapat dimuat.'),
                        subtitle: Text(NsErrorMapper.toUserMessage(snap.error!)),
                        trailing: IconButton(
                          tooltip: 'Coba muat riwayat lagi',
                          icon: const Icon(Icons.refresh),
                          onPressed: () => setState(() {
                            final id = store;
                            if (id != null) ledger = widget.appState.repository.fetchInventoryPage(id, page: ledgerPage, query: query);
                          }),
                        ),
                      );
                    final result = snap.data ?? const InventoryPage(movements: []);
                    final movements = result.movements;
                    if (movements.isEmpty && ledgerPage == 1)
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 22),
                        child: Row(
                          children: [
                            Icon(Icons.history, color: NsColors.textMuted),
                            SizedBox(width: 12),
                            Expanded(
                              child: Text('Belum ada perubahan stok.',
                                style: TextStyle(color: NsColors.textSecondary)),
                            ),
                          ],
                        ),
                      );
                    return Column(
                      children: [
                        for (var i = 0; i < movements.length; i++) ...[
                          if (i > 0) const Divider(height: 1),
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(movements[i].productName,
                                maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                              '${NsStatusDictionary.label(movements[i].kind)} • ${NsFormatters.dateTime(movements[i].createdAt)}',
                            ),
                            trailing: Text(
                              '${movements[i].quantityDelta > 0 ? '+' : ''}${movements[i].quantityDelta}',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                color: movements[i].quantityDelta > 0
                                    ? NsColors.statusSuccessText
                                    : movements[i].quantityDelta < 0
                                        ? NsColors.statusDangerText
                                        : NsColors.textSecondary,
                              ),
                            ),
                          ),
                        ],
                        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                          IconButton(tooltip:'Riwayat sebelumnya', onPressed: ledgerPage == 1 ? null : () => setState(() { ledgerPage--; ledger = widget.appState.repository.fetchInventoryPage(store!,page:ledgerPage,query:query); }), icon: const Icon(Icons.chevron_left)),
                          Text('Halaman $ledgerPage'),
                          IconButton(tooltip:'Riwayat berikutnya', onPressed: !result.hasMore ? null : () => setState(() { ledgerPage++; ledger = widget.appState.repository.fetchInventoryPage(store!,page:ledgerPage,query:query); }), icon: const Icon(Icons.chevron_right)),
                        ]),
                      ],
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      );
}

class ProductEditorScreen extends StatefulWidget {
  const ProductEditorScreen({
    super.key,
    required this.appState,
    this.productId,
    this.productSearchHint = '',
  });
  final SellerAppState appState;
  final String? productId;
  final String productSearchHint;
  @override
  State<ProductEditorScreen> createState() => _ProductEditorScreenState();
}

class _ProductEditorScreenState extends State<ProductEditorScreen>
    with WidgetsBindingObserver {
  final form = GlobalKey<FormState>();
  final scroll = ScrollController();
  final name = TextEditingController(),
      slug = TextEditingController(),
      description = TextEditingController(),
      category = TextEditingController(),
      price = TextEditingController();
  final picker = ImagePicker();
  Timer? autosave;
  Future<void> draftWrite = Future.value();
  late final String storeId, userId;
  Product? original;
  List<ProductVariant> variants = [
    const ProductVariant(sku: 'UTAMA', optionLabel: 'Standar', stockQty: 0, optionIds: []),
  ];
  List<GalleryPhoto> gallery = [];
  List<VariantGroup>? variantGroups = const [];
  String? categoryIcon;
  int variantPage = 0;
  final previews = <String, Uint8List>{};
  String? primaryImage, error, initializationError;
  Uint8List? pendingPreview;
  List<XFile> retryFiles = [];
  bool retryPrimary = false;
  String? retryReplaceUrl;
  bool editingPhoto = false;
  String status = 'draft';
  bool writeResultUnknown = false, confirmingRetry = false;
  bool initializing = true,
      saving = false,
      dirty = false,
      uploading = false,
      slugEdited = false;
  DateTime? draftSavedAt;
  int uploadDone = 0, uploadTotal = 0, editRevision = 0;
  String get resourceId => widget.productId ?? 'new';
  bool get busy => initializing || saving || uploading || editingPhoto;
  bool get currentEditor =>
      mounted &&
      widget.appState.activeStore?.id == storeId &&
      widget.appState.user?.id == userId;
  @override
  void initState() {
    super.initState();
    storeId = widget.appState.activeStore!.id;
    userId = widget.appState.user!.id;
    WidgetsBinding.instance.addObserver(this);
    for (final c in [name, slug, description, category, price]) {
      c.addListener(changed);
    }
    init();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) unawaited(saveDraft());
  }

  Future<void> init() async {
    if (!mounted) return;
    setState(() {
      initializing = true;
      initializationError = null;
      error = null;
    });
    try {
      if (widget.productId != null) {
        final p = await widget.appState.repository.fetchProductById(storeId,widget.productId!,query:widget.productSearchHint);
        if (!mounted) return;
        if (p == null)
          throw const FormatException(
            'Produk sudah tidak tersedia. Kembali dan muat ulang katalog.',
          );
        original = p;
        name.text = p.name;
        slug.text = p.slug;
        description.text = p.description;
        category.text = p.category;
        price.text = p.priceIdr.toString();
        status = p.status;
        variants = [...p.variants];
        variantGroups = p.variantGroups;
        categoryIcon = p.categoryIcon;
        gallery = [...p.gallery];
        primaryImage = p.primaryImageUrl;
        slugEdited = true;
      }
      final draft = await widget.appState.repository.drafts.loadDraft(
        userId: userId,
        storeId: storeId,
        resourceType: 'product',
        resourceId: resourceId,
      );
      if (!mounted) return;
      if (draft != null) {
        final restore = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Lanjutkan draft?'),
            content: Text(
              'Perubahan terakhir ${NsFormatters.dateTime(draft.updatedAt.toIso8601String())}. Draft ini belum disimpan ke toko.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Buang draft'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Lanjutkan'),
              ),
            ],
          ),
        );
        if (!mounted) return;
        if (restore == true) {
          final d = draft.data;
          writeResultUnknown = d['write_result_unknown'] == true;
          name.text = (d['name'] ?? '').toString();
          slug.text = (d['slug'] ?? '').toString();
          description.text = (d['description'] ?? '').toString();
          category.text = (d['category'] ?? '').toString();
          price.text = (d['price'] ?? '').toString();
          status = (d['status'] ?? 'draft').toString();
          primaryImage = d['primary']?.toString();
          gallery = ((d['gallery'] as List?) ?? [])
              .whereType<Map<String, dynamic>>()
              .map(GalleryPhoto.fromJson)
              .toList();
          final restored = ((d['variants'] as List?) ?? [])
              .whereType<Map<String, dynamic>>()
              .map(ProductVariant.fromJson)
              .toList();
          if (d['variant_schema'] == 2 && (original == null || d['variant_base'] == variantStructureRevision(original!))) {
            variantGroups = (d['variant_groups'] as List?)?.whereType<Map<String,dynamic>>().map(VariantGroup.fromJson).toList();
            variants = original == null ? restored : rebaseDraftVariantInventory(restored, original!.variants);
            categoryIcon = d['category_icon']?.toString();
          } else if (original?.variantGroups != null || (original != null && d['variant_schema'] == 2)) {
            error = 'Varian di server berubah sejak draft dibuat. Varian terbaru dipertahankan; periksa sebelum menyimpan.';
          } else if (original != null) {
            // A legacy draft has no stock revision. Never overwrite current
            // inventory using an old value or silently discard current SKUs.
            error = 'Draft lama dimuat. Periksa ulang varian dan stok yang diambil dari server.';
          } else {
            variantGroups = null;
            variants = restored;
          }
          dirty = true;
          draftSavedAt = draft.updatedAt;
          slugEdited = true;
        } else if (restore == false) {
          await deleteDraft();
        }
      }
      widget.appState.setHasUnsavedFormDraft(dirty);
    } catch (e) {
      if (mounted) initializationError = NsErrorMapper.toUserMessage(e);
    } finally {
      if (mounted) setState(() => initializing = false);
    }
  }

  void changed() {
    if (initializing || initializationError != null || !mounted) return;
    setState(() {
      dirty = true;
      editRevision++;
      draftSavedAt = null;
    });
    widget.appState.setHasUnsavedFormDraft(true);
    autosave?.cancel();
    autosave = Timer(
      const Duration(milliseconds: 850),
      () => unawaited(saveDraft()),
    );
  }

  Future<void> saveDraft() async {
    autosave?.cancel();
    if (!dirty || initializationError != null) return;
    final savedRevision = editRevision;
    final payload = <String, dynamic>{
      'name': name.text,
      'slug': slug.text,
      'description': description.text,
      'category': category.text,
      'price': price.text,
      'status': status,
      'primary': primaryImage,
      'gallery': gallery.map((g) => g.toJson()).toList(),
      'variant_schema': 2,
      'write_result_unknown': writeResultUnknown,
      'variant_base': original == null ? null : variantStructureRevision(original!),
      'variant_groups': variantGroups?.map((g) => g.toJson()).toList(),
      'category_icon': categoryIcon,
      'variants': variants
          .map((v) => {...v.toJson(), 'reserved_qty': v.reservedQty})
          .toList(),
    };
    final repository = widget.appState.repository;
    draftWrite = draftWrite.then(
      (_) => repository.drafts.saveDraft(
        userId: userId,
        storeId: storeId,
        resourceType: 'product',
        resourceId: resourceId,
        payload: payload,
      ),
    );
    try {
      await draftWrite;
      if (mounted && editRevision == savedRevision)
        setState(() => draftSavedAt = DateTime.now());
    } catch (_) {
      draftWrite = Future.value();
      if (mounted)
        setState(
          () => error =
              'Draft belum tersimpan di perangkat. Coba simpan draft lagi sebelum keluar.',
        );
    }
  }

  Future<void> deleteDraft() async {
    autosave?.cancel();
    await draftWrite;
    await widget.appState.repository.drafts.deleteDraft(
      userId: userId,
      storeId: storeId,
      resourceType: 'product',
      resourceId: resourceId,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    autosave?.cancel();
    // Snapshot before disposing controllers. All outstanding writes are serialized.
    if (dirty) unawaited(saveDraft());
    widget.appState.setHasUnsavedFormDraft(false);
    for (final c in [name, slug, description, category, price]) {
      c.dispose();
    }
    scroll.dispose();
    super.dispose();
  }

  Future<bool> confirmExit() async {
    if (!dirty) return true;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Simpan perubahan dulu?'),
        content: Text(
          writeResultUnknown
              ? 'Simpan salinan perubahan di perangkat dan periksa katalog untuk memastikan hasil penyimpanan.'
              : 'Simpan draft untuk melanjutkan nanti. Perubahan belum disimpan ke toko.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'stay'),
            child: const Text('Tetap edit'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            child: const Text('Buang'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'draft'),
            child: const Text('Simpan draft'),
          ),
        ],
      ),
    );
    if (!mounted) return false;
    if (result == 'draft') {
      await saveDraft();
      if (draftSavedAt == null || !mounted) return false;
    } else if (result == 'discard') {
      try {
        await deleteDraft();
      } catch (_) {
        return false;
      }
    } else {
      return false;
    }
    if (!mounted) return false;
    setState(() => dirty = false);
    widget.appState.setHasUnsavedFormDraft(false);
    return true;
  }

  Future<void> choosePhoto({required bool primary}) async {
    if (!widget.appState.activeRole.canManageCatalog ||
        busy ||
        (!primary && gallery.length >= AppConfig.maxGalleryPhotos)) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text('Foto produk'),
              subtitle: Text('JPG, PNG, atau WebP • maksimal 5 MB per foto'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Pilih dari galeri'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Ambil foto'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;
    try {
      List<XFile> files;
      if (!primary && source == ImageSource.gallery) {
        files = await picker.pickMultiImage(
          maxWidth: 1800,
          maxHeight: 1800,
          imageQuality: 85,
        );
      } else {
        final file = await picker.pickImage(
          source: source,
          maxWidth: 1800,
          maxHeight: 1800,
          imageQuality: 85,
        );
        files = file == null ? [] : [file];
      }
      if (!mounted || files.isEmpty) return;
      if (!primary &&
          files.length + gallery.length > AppConfig.maxGalleryPhotos) {
        setState(
          () => error =
              'Sisa galeri ${12 - gallery.length} foto. Pilih lebih sedikit foto.',
        );
        return;
      }
      await uploadPhotos(files, primary: primary);
    } catch (e) {
      if (mounted)
        setState(
          () => error =
              'Foto belum dapat dibuka. Periksa izin kamera/galeri dan coba lagi.',
        );
    }
  }

  Future<void> editPhoto({String? galleryUrl}) async {
    if (busy || !widget.appState.activeRole.canManageCatalog) return;
    final url = galleryUrl ?? primaryImage;
    if (url == null) return;
    setState(() => editingPhoto = true);
    try {
      final bytes = previews[url] ??
          await widget.appState.repository.fetchMediaBytes(url);
      if (!mounted) return;
      final edited = await Navigator.of(context).push<Uint8List>(
        MaterialPageRoute(builder: (_) => PhotoReviewScreen(bytes: bytes)),
      );
      if (edited == null || !mounted || identical(edited, bytes)) return;
      await uploadPhotos(
        [XFile.fromData(edited, name: 'product-photo')],
        primary: galleryUrl == null,
        replaceUrl: galleryUrl,
      );
    } catch (e) {
      if (mounted) setState(() => error = NsErrorMapper.toUserMessage(e));
    } finally {
      if (mounted) setState(() => editingPhoto = false);
    }
  }

  Future<void> uploadPhotos(
    List<XFile> files, {
    required bool primary,
    String? replaceUrl,
  }) async {
    setState(() {
      uploading = true;
      error = null;
      uploadDone = 0;
      uploadTotal = files.length;
      retryFiles = [];
    });
    for (var i = 0; i < files.length && mounted; i++) {
      try {
        final bytes = await files[i].readAsBytes();
        if (bytes.isEmpty ||
            bytes.lengthInBytes > AppConfig.maxMediaUploadBytes)
          throw const FormatException('Foto maksimal 5 MB.');
        String? mime;
        if (bytes.length >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8)
          mime = 'image/jpeg';
        if (bytes.length >= 8 &&
            bytes[0] == 0x89 &&
            bytes[1] == 0x50 &&
            bytes[2] == 0x4e &&
            bytes[3] == 0x47) mime = 'image/png';
        if (bytes.length >= 12 &&
            String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
            String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP')
          mime = 'image/webp';
        if (mime == null)
          throw const FormatException('Gunakan JPG, PNG, atau WebP.');
        if (!mounted) return;
        setState(() => pendingPreview = bytes);
        final result = await widget.appState.repository.uploadMediaBytes(
          storeId: storeId,
          bytes: bytes,
          mimeType: mime,
        );
        if (!mounted) return;
        if (result.url.isEmpty)
          throw const FormatException(
            'Alamat foto belum diterima. Coba unggah lagi.',
          );
        setState(() {
          if (primary) {
            previews.remove(primaryImage);
            primaryImage = result.url;
          } else {
            if (replaceUrl == null) {
              gallery.add(GalleryPhoto(url: result.url));
            } else {
              final index = gallery.indexWhere((g) => g.url == replaceUrl);
              if (index >= 0) {
                gallery[index] = gallery[index].copyWith(url: result.url);
                previews.remove(replaceUrl);
              }
            }
          }
          previews[result.url] = bytes;
          uploadDone++;
          pendingPreview = null;
        });
        changed();
      } catch (e) {
        if (mounted)
          setState(() {
            retryFiles = files.sublist(i);
            retryPrimary = primary;
            retryReplaceUrl = replaceUrl;
            error =
                'Foto ${i + 1} belum diunggah. ${NsErrorMapper.toUserMessage(e)} Foto yang berhasil tetap ada.';
          });
        break;
      }
    }
    if (mounted) setState(() => uploading = false);
  }

  Future<String?> uploadVariantPhoto() async {
    final file = await picker.pickImage(source: ImageSource.gallery, maxWidth: 1800, maxHeight: 1800, imageQuality: 85);
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty || bytes.length > AppConfig.maxMediaUploadBytes) throw const FormatException('Foto maksimal 5 MB.');
    String? mime;
    if (bytes.length >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8) mime = 'image/jpeg';
    if (bytes.length >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4e && bytes[3] == 0x47) mime = 'image/png';
    if (bytes.length >= 12 && String.fromCharCodes(bytes.sublist(0,4)) == 'RIFF' && String.fromCharCodes(bytes.sublist(8,12)) == 'WEBP') mime = 'image/webp';
    if (mime == null) throw const FormatException('Gunakan JPG, PNG, atau WebP.');
    final result = await widget.appState.repository.uploadMediaBytes(storeId: storeId, bytes: bytes, mimeType: mime);
    if (result.url.isEmpty) throw const FormatException('Foto belum berhasil diunggah.');
    return result.url;
  }

  Future<void> changeGroups({bool regenerate = false}) async {
    if (busy || !widget.appState.activeRole.canManageCatalog) return;
    final converted = variantGroups == null
        ? convertLegacyVariants(variants)
        : (groups: variantGroups!, rows: variants);
    final next = regenerate ? converted.groups : await showDialog<List<VariantGroup>>(
      context: context, barrierDismissible: false,
      builder: (_) => VariantGroupDialog(groups: converted.groups, upload: uploadVariantPhoto));
    if (!mounted || next == null) return;
    try {
      final rows = reconcileVariantGroups(converted.groups, converted.rows, next, regenerate: regenerate);
      if (rows.isEmpty) throw const FormatException('Aktifkan kembali minimal satu kombinasi.');
      final retained = rows.map((r) => r.id).whereType<String>().toSet();
      final removed = converted.rows.where((r) => r.id != null && !retained.contains(r.id)).toList();
      if (removed.any((r) => r.reservedQty > 0)) throw const FormatException('Kombinasi yang masih dipesan tidak dapat dihapus.');
      if (removed.isNotEmpty) {
        final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
          title: const Text('Ubah kombinasi?'),
          content: Text('${removed.length} SKU lama akan diarsipkan beserta stoknya. Kombinasi yang tetap cocok mempertahankan SKU dan stok.'),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Lanjutkan'))]));
        if (confirmed != true || !mounted) return;
      }
      setState(() { variantGroups = next; variants = rows; variantPage = 0; });
      changed();
    } on FormatException catch (e) {
      setState(() => error = e.message);
    }
  }

  Future<void> editVariant([int? index]) async {
    if (busy || !widget.appState.activeRole.canManageCatalog) return;
    final result = await showDialog<ProductVariant>(
      context: context,
      builder: (_) => ProductVariantDialog(
        variant: index == null ? null : variants[index],
        structured: variantGroups != null,
        uploadPhoto: uploadVariantPhoto,
        otherSkus: variants
            .asMap()
            .entries
            .where((e) => e.key != index)
            .map((e) => e.value.sku.toLowerCase())
            .toSet(),
      ),
    );
    if (result != null && mounted) {
      setState(() {
        if (index == null) {
          variants.add(result);
        } else {
          variants[index] = result;
        }
      });
      changed();
    }
  }

  Future<void> save() async {
    if (busy || confirmingRetry || initializationError != null ||
        !widget.appState.activeRole.canManageCatalog ||
        widget.appState.isOffline || !currentEditor) return;
    FocusManager.instance.primaryFocus?.unfocus();
    if (!form.currentState!.validate()) {
      await scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
      return;
    }
    if (variants.isEmpty ||
        variants.any(
          (v) => v.sku.trim().isEmpty || v.stockQty < v.reservedQty,
        )) {
      setState(
        () => error = 'Lengkapi SKU dan stok pada bagian Varian & stok.',
      );
      return;
    }
    if (writeResultUnknown) {
      confirmingRetry = true;
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Ulangi penyimpanan?'),
          content: const Text('Penyimpanan sebelumnya mungkin berhasil. Pastikan data terakhir di katalog sebelum mencoba lagi.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Kembali')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Ulangi simpan')),
          ],
        ),
      );
      confirmingRetry = false;
      if (proceed != true || !currentEditor || !widget.appState.activeRole.canManageCatalog || widget.appState.isOffline) return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      if (original != null) {
        final latest = await widget.appState.repository.fetchProductById(storeId,original!.id,query: original!.variants.firstOrNull?.sku ?? original!.name);
        if (latest == null || variantStructureRevision(latest) != variantStructureRevision(original!)) {
          throw const FormatException('Varian berubah di perangkat lain. Kembali dan muat ulang produk sebelum menyimpan.');
        }
      }
      if (!currentEditor || !widget.appState.activeRole.canManageCatalog ||
          widget.appState.isOffline) return;
      final product = Product(
        id: original?.id ?? '',
        slug: NsSlugUtils.normalize(slug.text),
        name: name.text.trim(),
        description: description.text.trim(),
        priceIdr: int.parse(price.text),
        category: category.text.trim(),
        primaryImageUrl: primaryImage,
        gallery: [...gallery],
        status: status,
        variants: [...variants],
        variantGroups: variantGroups,
        categoryIcon: categoryIcon == original?.categoryIcon && category.text.trim() != original?.category ? null : categoryIcon,
      );
      await widget.appState.repository.saveProduct(
        storeId: storeId,
        product: product,
        isUpdate: original != null,
        role: widget.appState.activeRole,
      );
      autosave?.cancel();
      dirty = false;
      writeResultUnknown = false;
      // Server success is authoritative; a local cleanup failure must not repeat POST.
      try {
        await deleteDraft();
      } catch (_) {}
      if (!currentEditor) return;
      widget.appState.setHasUnsavedFormDraft(false);
      widget.appState.notifyStoreDataMutated();
      setState(() => saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Produk berhasil disimpan.')),
      );
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) await Navigator.of(context).maybePop();
    } catch (e) {
      if (mounted) {
        setState(() {
          error = NsErrorMapper.toUserMessage(e);
          if (e is ApiException && e.machineCode == 'WRITE_RESULT_UNKNOWN') {
            writeResultUnknown = true;
            draftSavedAt = null;
            editRevision++;
          }
        });
        if (writeResultUnknown && dirty) await saveDraft();
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget section(String title, String subtitle, List<Widget> children) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 5),
            Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 16),
            ...children,
          ],
        ),
      );
  @override
  Widget build(BuildContext context) => NsFormExitGuard(
        dirty: dirty,
        busy: busy,
        confirmExit: confirmExit,
        child: Scaffold(
          appBar: AppBar(
            title: Text(
                widget.productId == null ? 'Tambah produk' : 'Edit produk'),
            leading:
                BackButton(onPressed: () => Navigator.of(context).maybePop()),
            actions: [
              IconButton(
                tooltip: 'Simpan draft di perangkat',
                onPressed: busy || initializationError != null
                    ? null
                    : () async {
                        await saveDraft();
                        if (mounted && draftSavedAt != null)
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Draft disimpan di perangkat.'),
                            ),
                          );
                      },
                icon: const Icon(Icons.save_outlined),
              ),
            ],
          ),
          bottomNavigationBar: initializationError != null ? null : SafeArea(
            minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (error != null)
                  Semantics(
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        error!,
                        style:
                            const TextStyle(color: NsColors.statusDangerText),
                      ),
                    ),
                  ),
                if (error != null &&
                    RegExp(r'paket|kuota|langganan', caseSensitive: false)
                        .hasMatch(error!))
                  TextButton.icon(
                    onPressed:
                        busy ? null : () => context.push('/toko/billing'),
                    icon: const Icon(Icons.upgrade),
                    label: const Text('Lihat paket & upgrade'),
                  ),
                if (widget.appState.isOffline)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 6),
                    child: Text('Sedang offline. Simpan draft di perangkat dan lanjutkan saat terhubung.'),
                  ),
                if (dirty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      writeResultUnknown
                          ? (draftSavedAt == null
                              ? 'Hasil penyimpanan belum terkonfirmasi'
                              : 'Draft aman di perangkat • periksa hasil simpan di katalog')
                          : (draftSavedAt == null
                              ? 'Perubahan belum disimpan ke toko'
                              : 'Draft aman di perangkat • belum disimpan ke toko'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: busy ||
                            widget.appState.isOffline ||
                            !widget.appState.activeRole.canManageCatalog ||
                            (widget.productId != null && original == null)
                        ? null
                        : save,
                    icon: saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.check, size: 20),
                    label: Text(saving ? 'Menyimpan…' : 'Simpan produk'),
                  ),
                ),
              ],
            ),
          ),
          body: initializing
              ? const Center(child: CircularProgressIndicator())
              : initializationError != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('Produk belum dapat dibuka.', style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 8),
                        Text(initializationError!, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        FilledButton.icon(onPressed: init, icon: const Icon(Icons.refresh), label: const Text('Coba lagi')),
                      ],
                    ),
                  ),
                )
              : AbsorbPointer(
                  absorbing: saving,
                  child: Form(
                    key: form,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    child: ListView(
                      controller: scroll,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                      children: [
                        if (!widget.appState.activeRole.canManageCatalog)
                          const Padding(
                            padding: EdgeInsets.only(bottom: 16),
                            child: Text('Akun ini hanya dapat melihat produk.'),
                          ),
                        section(
                          'Informasi produk',
                          'Kolom bertanda * wajib diisi.',
                          [
                            TextFormField(
                              controller: name,
                              readOnly:
                                  !widget.appState.activeRole.canManageCatalog,
                              maxLength: 160,
                              textCapitalization: TextCapitalization.words,
                              textInputAction: TextInputAction.next,
                              decoration: const InputDecoration(
                                labelText: 'Nama produk *',
                                hintText: 'Kemeja batik lengan pendek',
                              ),
                              onChanged: (v) {
                                if (!slugEdited && widget.productId == null)
                                  slug.text = NsSlugUtils.normalize(v);
                              },
                              validator: (v) => v!.trim().length < 2
                                  ? 'Nama produk minimal 2 karakter.'
                                  : null,
                            ),
                            const SizedBox(height: 18),
                            TextFormField(
                              controller: slug,
                              readOnly:
                                  !widget.appState.activeRole.canManageCatalog,
                              textInputAction: TextInputAction.next,
                              onChanged: (_) => slugEdited = true,
                              decoration: const InputDecoration(
                                labelText: 'Link produk *',
                                hintText: 'kemeja-batik',
                                helperText:
                                    'Bagian akhir alamat produk. Gunakan huruf kecil, angka, dan tanda hubung.',
                              ),
                              validator: (v) => NsSlugUtils.validate(
                                v!.trim(),
                                entityLabel: 'Link produk',
                              ),
                            ),
                            const SizedBox(height: 18),
                            TextFormField(
                              controller: description,
                              readOnly:
                                  !widget.appState.activeRole.canManageCatalog,
                              maxLength: 10000,
                              maxLines: 4,
                              textCapitalization: TextCapitalization.sentences,
                              decoration: const InputDecoration(
                                labelText: 'Deskripsi (opsional)',
                                hintText:
                                    'Bahan, ukuran, warna, dan cara perawatan.',
                              ),
                            ),
                            const SizedBox(height: 18),
                            TextFormField(
                              controller: category,
                              readOnly:
                                  !widget.appState.activeRole.canManageCatalog,
                              maxLength: 80,
                              textInputAction: TextInputAction.next,
                              decoration: const InputDecoration(
                                labelText: 'Kategori *',
                                hintText: 'Pakaian pria',
                                helperText:
                                    'Kelompok produk yang membantu pembeli mencari barang.',
                              ),
                              validator: (v) => v!.trim().isEmpty
                                  ? 'Isi kategori produk.'
                                  : null,
                            ),
                            DropdownButtonFormField<String>(
                              initialValue: categoryIcon ?? 'keep',
                              isExpanded: true,
                              decoration: const InputDecoration(labelText: 'Ikon kategori', helperText: 'Ikon berlaku untuk kategori ini di toko.'),
                              items: [
                                const DropdownMenuItem(value: 'keep', child: Text('Pertahankan ikon yang ada')),
                                const DropdownMenuItem(value: '', child: Text('Tanpa ikon')),
                                for (final key in const <String>['dompet', 'jam-tangan', 'kacamata', 'sandal', 'sepatu', 'tas', 'topi', 'celana-batik', 'dress-batik', 'kain-batik', 'kebaya', 'kemeja-batik', 'sarung-batik', 'baju-koko', 'gamis', 'hijab', 'mukena', 'peci', 'sajadah', 'sarung', 'celana', 'dress', 'hoodie', 'jaket', 'kaos', 'kemeja', 'rok', 'lipstik', 'parfum', 'sabun', 'skincare', 'ayam-goreng', 'bakso', 'kue', 'mie', 'nasi', 'roti', 'sate', 'air-mineral', 'es-teh', 'jus', 'kopi', 'susu', 'teh', 'hadiah', 'kerajinan', 'panci', 'semua', 'tanaman', 'beras', 'buah', 'bumbu', 'minyak-goreng', 'sayur', 'telur', 'biskuit', 'cokelat', 'donat', 'es-krim', 'keripik', 'permen']) DropdownMenuItem(value: key, child: Text(key.replaceAll('-', ' '))),
                              ],
                              onChanged: busy || !widget.appState.activeRole.canManageCatalog ? null : (value) { setState(() => categoryIcon = value == 'keep' ? null : value); changed(); },
                            ),
                            const SizedBox(height: 18),
                            TextFormField(
                              controller: price,
                              readOnly:
                                  !widget.appState.activeRole.canManageCatalog,
                              keyboardType: TextInputType.number,
                              textInputAction: TextInputAction.done,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                              ],
                              decoration: const InputDecoration(
                                labelText: 'Harga dasar *',
                                prefixText: 'Rp ',
                                hintText: '150000',
                                helperText:
                                    'Harga per barang. Harga khusus dapat diatur pada varian.',
                              ),
                              validator: (v) => int.tryParse(v ?? '') == null
                                  ? 'Isi harga dalam rupiah.'
                                  : int.parse(v!) > 1000000000
                                      ? 'Harga maksimal Rp1.000.000.000.'
                                      : null,
                            ),
                          ],
                        ),
                        section(
                          'Foto produk',
                          'Ketuk foto untuk memperbesar. Foto utama tampil pada katalog.',
                          [
                            AspectRatio(
                              aspectRatio: 1.3,
                              child: NsProductImage(
                                repository: widget.appState.repository,
                                url: primaryImage,
                                bytes: previews[primaryImage],
                                fit: BoxFit.contain,
                                label: 'Foto utama',
                              ),
                            ),
                            Wrap(
                              spacing: 8,
                              children: [
                                TextButton.icon(
                                  onPressed: busy
                                      ? null
                                      : () => choosePhoto(primary: true),
                                  icon: const Icon(Icons.add_a_photo_outlined),
                                  label: Text(
                                    primaryImage == null
                                        ? 'Tambah foto utama'
                                        : 'Ganti foto utama',
                                  ),
                                ),
                                if (primaryImage != null)
                                  TextButton.icon(
                                    onPressed: busy ? null : () => editPhoto(),
                                    icon: const Icon(Icons.crop_rotate),
                                    label: const Text('Putar / potong'),
                                  ),
                                if (primaryImage != null)
                                  TextButton(
                                    onPressed: busy
                                        ? null
                                        : () {
                                            setState(() {
                                              previews.remove(primaryImage);
                                              primaryImage = null;
                                            });
                                            changed();
                                          },
                                    child: const Text('Hapus foto utama'),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'Galeri tambahan (${gallery.length}/12)',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              'Tahan pegangan untuk mengurutkan atau gunakan menu foto.',
                            ),
                            ReorderableListView.builder(
                              shrinkWrap: true,
                              physics: const NeverScrollableScrollPhysics(),
                              buildDefaultDragHandles: false,
                              itemCount: gallery.length,
                              onReorder: (old, next) {
                                if (busy) return;
                                setState(() {
                                  if (next > old) next--;
                                  final item = gallery.removeAt(old);
                                  gallery.insert(next, item);
                                });
                                changed();
                              },
                              itemBuilder: (context, i) => ListTile(
                                key: ValueKey(gallery[i].url),
                                contentPadding: EdgeInsets.zero,
                                leading: SizedBox(
                                  width: 64,
                                  height: 64,
                                  child: NsProductImage(
                                    repository: widget.appState.repository,
                                    url: gallery[i].url,
                                    bytes: previews[gallery[i].url],
                                    label: 'Foto galeri ${i + 1}',
                                  ),
                                ),
                                title: Text('Foto ${i + 1}'),
                                subtitle: ReorderableDragStartListener(
                                  index: i,
                                  enabled: !busy,
                                  child: const Padding(
                                    padding: EdgeInsets.all(8),
                                    child: Icon(Icons.drag_handle),
                                  ),
                                ),
                                trailing: PopupMenuButton<String>(
                                  enabled: !busy,
                                  tooltip: 'Atur foto ${i + 1}',
                                  onSelected: (action) {
                                    if (action == 'edit-photo') {
                                      editPhoto(galleryUrl: gallery[i].url);
                                      return;
                                    }
                                    setState(() {
                                      if (action == 'remove') {
                                        previews.remove(gallery[i].url);
                                        gallery.removeAt(i);
                                      }
                                      if (action == 'up') {
                                        final item = gallery.removeAt(i);
                                        gallery.insert(i - 1, item);
                                      }
                                      if (action == 'down') {
                                        final item = gallery.removeAt(i);
                                        gallery.insert(i + 1, item);
                                      }
                                    });
                                    changed();
                                  },
                                  itemBuilder: (_) => [
                                    const PopupMenuItem(
                                      value: 'edit-photo',
                                      child: Text('Putar / potong'),
                                    ),
                                    if (i > 0)
                                      const PopupMenuItem(
                                        value: 'up',
                                        child: Text('Pindahkan ke atas'),
                                      ),
                                    if (i < gallery.length - 1)
                                      const PopupMenuItem(
                                        value: 'down',
                                        child: Text('Pindahkan ke bawah'),
                                      ),
                                    const PopupMenuItem(
                                      value: 'remove',
                                      child: Text('Hapus dari galeri'),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: busy || gallery.length >= 12
                                  ? null
                                  : () => choosePhoto(primary: false),
                              icon: const Icon(
                                  Icons.add_photo_alternate_outlined),
                              label: const Text('Tambah foto galeri'),
                            ),
                            if (pendingPreview != null)
                              SizedBox(
                                height: 120,
                                child: NsProductImage(
                                  repository: widget.appState.repository,
                                  bytes: pendingPreview,
                                  fit: BoxFit.contain,
                                  label: 'Foto yang sedang diunggah',
                                ),
                              ),
                            if (uploading) ...[
                              LinearProgressIndicator(
                                value: uploadTotal == 0
                                    ? null
                                    : uploadDone / uploadTotal,
                              ),
                              Text(
                                'Mengunggah foto ${uploadDone + 1} dari $uploadTotal…',
                              ),
                            ],
                            if (retryFiles.isNotEmpty && !uploading)
                              OutlinedButton.icon(
                                onPressed: () => uploadPhotos(
                                  [...retryFiles],
                                  primary: retryPrimary,
                                  replaceUrl: retryReplaceUrl,
                                ),
                                icon: const Icon(Icons.refresh),
                                label:
                                    Text('Coba lagi ${retryFiles.length} foto'),
                              ),
                          ],
                        ),
                        section(
                          'Varian & stok',
                          'Atur kelompok, pilihan, SKU, harga, stok, dan foto. Tanpa kelompok berarti satu SKU.',
                          [
                            OutlinedButton.icon(
                              onPressed: busy || !widget.appState.activeRole.canManageCatalog ? null : () => changeGroups(),
                              icon: const Icon(Icons.tune),
                              label: Text(variantGroups == null ? 'Ubah ke kelompok varian' : 'Atur ${variantGroups!.length} kelompok'),
                            ),
                            if (variantGroups != null && variantGroups!.isNotEmpty)
                              OutlinedButton.icon(onPressed: busy || !widget.appState.activeRole.canManageCatalog ? null : () => changeGroups(regenerate: true), icon: const Icon(Icons.refresh), label: const Text('Pulihkan kombinasi yang dikecualikan')),
                            Text('${variants.length} kombinasi'),
                            for (var i = variantPage * 20; i < variants.length && i < (variantPage + 1) * 20; i++)
                              Card(
                                margin: const EdgeInsets.only(bottom: 10),
                                child: ListTile(
                                  title: Text(variants[i].optionLabel),
                                  subtitle: Text(
                                    'SKU ${variants[i].sku}\n${variants[i].availableStock} tersedia • ${variants[i].reservedQty} dipesan\n${variants[i].status == 'inactive' ? 'Nonaktif' : 'Aktif'}',
                                  ),
                                  isThreeLine: true,
                                  onTap: () => editVariant(i),
                                  trailing: PopupMenuButton<String>(
                                    enabled: !busy && widget.appState.activeRole.canManageCatalog,
                                    tooltip:
                                        'Opsi varian ${variants[i].optionLabel}',
                                    onSelected: (action) async {
                                      if (action == 'edit') editVariant(i);
                                      if (action == 'remove') {
                                        if (variants[i].id != null) {
                                          final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
                                            title: const Text('Kecualikan SKU?'),
                                            content: Text('SKU ${variants[i].sku} akan diarsipkan setelah produk disimpan. Stok riwayatnya tidak dipindahkan ke SKU baru.'),
                                            actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Kecualikan'))],
                                          ));
                                          if (confirmed != true || !mounted) return;
                                        }
                                        setState(() { variants.removeAt(i); if (variantPage * 20 >= variants.length && variantPage > 0) variantPage--; });
                                        changed();
                                      }
                                    },
                                    itemBuilder: (_) => [
                                      const PopupMenuItem(
                                        value: 'edit',
                                        child: Text('Edit varian'),
                                      ),
                                      if (variants.length > 1 &&
                                          variants[i].reservedQty == 0)
                                        const PopupMenuItem(
                                          value: 'remove',
                                          child: Text('Kecualikan kombinasi'),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            if (variants.length > 20) Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                IconButton(tooltip: 'Sebelumnya', onPressed: variantPage == 0 ? null : () => setState(() => variantPage--), icon: const Icon(Icons.chevron_left)),
                                Text('${variantPage + 1} / ${(variants.length / 20).ceil()}'),
                                IconButton(tooltip: 'Berikutnya', onPressed: (variantPage + 1) * 20 >= variants.length ? null : () => setState(() => variantPage++), icon: const Icon(Icons.chevron_right)),
                              ],
                            ),
                            if (variantGroups == null) OutlinedButton.icon(
                              onPressed: busy || !widget.appState.activeRole.canManageCatalog || variants.length >= 500
                                  ? null
                                  : () => editVariant(),
                              icon: const Icon(Icons.add),
                              label: const Text('Tambah varian'),
                            ),
                          ],
                        ),
                        section(
                          'Status produk',
                          'Aktif: dapat dijual jika toko terbit. Draft dan arsip disembunyikan dari pembeli.',
                          [
                            DropdownButtonFormField<String>(
                              initialValue: status,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Status publikasi',
                              ),
                              items: const [
                                DropdownMenuItem(
                                  value: 'draft',
                                  child: Text('Draft — belum dijual'),
                                ),
                                DropdownMenuItem(
                                  value: 'active',
                                  child: Text('Aktif — siap dijual'),
                                ),
                                DropdownMenuItem(
                                  value: 'archived',
                                  child: Text('Arsip — sembunyikan'),
                                ),
                              ],
                              onChanged: busy
                                  ? null
                                  : (v) {
                                      if (v != null) {
                                        setState(() => status = v);
                                        changed();
                                      }
                                    },
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
        ),
      );
}
