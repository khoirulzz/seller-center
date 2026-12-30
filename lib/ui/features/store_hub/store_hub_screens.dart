import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/formatters.dart';
import '../../../core/widgets/ns_product_image.dart';
import '../../../core/widgets/ns_form_exit_guard.dart';
import '../../../core/widgets/ns_widgets.dart';
import '../../../core/theme/ns_colors.dart';
import '../../../core/errors/ns_error_mapper.dart';
import '../../../core/errors/api_exception.dart';
import '../../../core/config/status_dictionary.dart';
import '../../../domain/models/seller_models.dart';
import '../../state/seller_app_state.dart';
import '../onboarding/seller_feature_guide.dart';

class StoreHubScreen extends StatelessWidget {
  const StoreHubScreen({super.key, required this.appState});
  final SellerAppState appState;
  Widget item(
    BuildContext context,
    String icon,
    String title,
    String subtitle,
    String route,
  ) =>
      Card(
        margin: const EdgeInsets.only(bottom: 10),
        child: ListTile(
          leading: NsIcon(icon, color: NsColors.brandAction),
          title:
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(subtitle),
          trailing: const NsIcon('chevron-right', size: 18),
          onTap: () => context.push(route),
        ),
      );
  @override
  Widget build(BuildContext context) => ListView(
        key: const PageStorageKey('store-hub'),
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            appState.activeStore?.name ?? 'Pilih toko',
            key: const Key('store-hub-shop-name'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 6),
          if (appState.user != null)
            Text(
              appState.user!.email,
              key: const Key('store-hub-account-email'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: NsColors.textSecondary,
                  ),
            ),
          const SizedBox(height: 24),
          Text('Pengelolaan toko',
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          item(context, 'mail', 'Chat pelanggan',
              'Baca dan balas percakapan pembeli', '/chat'),
          if (appState.activeRole.canManageSettings)
            item(context, 'shield', 'Penanggung jawab',
                'Profil pribadi dan kontak operasional', '/responsible'),
          item(
            context,
            'settings',
            'Pengaturan toko',
            'Identitas, tampilan, pengiriman, dan pembayaran',
            '/toko/settings',
          ),
          if (appState.activeRole.canManageSettings)
            item(
              context,
              'check',
              'Kesiapan publikasi',
              'Periksa syarat dan terbitkan toko',
              '/toko/readiness',
            ),
          if (appState.activeRole.canViewCustomersAndAnalytics)
            item(
              context,
              'users',
              'Pelanggan',
              'Cari pelanggan dan ringkasan pembelian',
              '/toko/customers',
            ),
          if (appState.activeRole.canChooseBillingPlan)
            item(
              context,
              'credit-card',
              'Paket & tagihan',
              'Langganan aktif, invoice, dan penggunaan',
              '/toko/billing',
            ),
          const SizedBox(height: 16),
          Text('Akun', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          item(
            context,
            'refresh',
            'Pembaruan aplikasi',
            'Periksa versi dan pembaruan otomatis',
            '/app-update',
          ),
          item(
            context,
            'shield',
            'Keamanan akun',
            'Ubah kata sandi akun seller',
            '/toko/account',
          ),
          const SizedBox(height: 16),
          Text('Bantuan', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: ListTile(
              leading: const NsIcon('help', color: NsColors.brandAction),
              title: const Text('Panduan fitur',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('Kenali menu dan cara mulai mengelola toko'),
              trailing: const NsIcon('chevron-right', size: 18),
              onTap: SellerGuideScope.maybeOf(context)?.replay,
            ),
          ),
          TextButton.icon(
            icon: const NsIcon('logout', color: NsColors.brandAction),
            label: const Text('Keluar dari akun'),
            onPressed: () async {
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (d) => AlertDialog(
                  title: const Text('Keluar dari akun?'),
                  content: const Text('Sesi akan diakhiri pada perangkat ini.'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(d, false),
                      child: const Text('Kembali'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(d, true),
                      child: const Text('Keluar'),
                    ),
                  ],
                ),
              );
              if (confirmed == true && context.mounted)
                await appState.signOut();
            },
          ),
        ],
      );
}

class StoreSettingsScreen extends StatefulWidget {
  const StoreSettingsScreen({super.key, required this.appState});
  final SellerAppState appState;
  @override
  State<StoreSettingsScreen> createState() => _StoreSettingsScreenState();
}

class _StoreSettingsScreenState extends State<StoreSettingsScreen> {
  late Future<StoreSettings> future;
  final names = <String, TextEditingController>{
    'name': TextEditingController(),
    'description': TextEditingController(),
    'phone': TextEditingController(),
    'address': TextEditingController(),
    'shipping': TextEditingController(),
    'bank': TextEditingController(),
    'policies': TextEditingController(),
    'hero': TextEditingController(),
    'accent': TextEditingController(),
    'hours': TextEditingController(),
    'threshold': TextEditingController(),
  };
  final form = GlobalKey<FormState>();
  late final MerchantStore boundStore;
  bool hydrating = true;
  StoreSettings? current;
  bool pickup = true, delivery = false, busy = false, dirty = false;
  String? error;
  String? logoUrl, heroUrl, qrisKey;
  StoreTheme? theme;
  StoreThemeOptions? themeOptions;
  List<StoreBanner>? banners;
  bool get canEdit => !busy && !widget.appState.isOffline &&
      widget.appState.activeRole.canManageSettings;
  StoreTheme get selectedTheme => theme ?? StoreTheme.atelier;
  StorePhotoShape get selectedPhoto => themeOptions?.photo ?? selectedTheme.photo;
  bool get compact => themeOptions?.compact ?? selectedTheme.compact;
  bool get pattern => themeOptions?.pattern ?? selectedTheme.pattern;

  String get storeId => boundStore.id;
  @override
  void initState() {
    super.initState();
    boundStore = widget.appState.activeStore!;
    for (final c in names.values) {
      c.addListener(onDirty);
    }
    future = widget.appState.repository.fetchSettings(
      storeId: storeId,
      store: widget.appState.activeStore!,
    );
    future.then((d) {
      if (!mounted) return;
      current = d;
      names['name']!.text = d.storeName;
      names['description']!.text = d.storeDescription;
      names['phone']!.text = d.contactPhone;
      names['address']!.text = d.pickupAddress;
      names['shipping']!.text = d.shippingFeeIdr.toString();
      names['bank']!.text = d.bankDetails;
      names['policies']!.text = d.policies;
      names['hero']!.text = d.heroTitle;
      names['accent']!.text = d.accent;
      names['hours']!.text = d.openingHours;
      names['threshold']!.text = d.lowStockThreshold.toString();
      pickup = d.pickupEnabled;
      delivery = d.deliveryEnabled;
      logoUrl = d.logoUrl;
      heroUrl = d.heroImageUrl;
      qrisKey = d.qrisMediaKey;
      theme = d.theme;
      themeOptions = d.themeOptions;
      banners = d.banners == null ? null : [...d.banners!];
      hydrating = false;
      setState(() => dirty = false);
      widget.appState.setHasUnsavedFormDraft(false);
    }).catchError((Object _) {});
  }

  void onDirty() {
    if (hydrating || current == null || !mounted) return;
    if (!dirty) setState(() => dirty = true);
    widget.appState.setHasUnsavedFormDraft(true);
  }

  @override
  void dispose() {
    widget.appState.setHasUnsavedFormDraft(false);
    for (final c in names.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<bool> confirmExit() async {
    if (!dirty) return true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Perubahan belum disimpan'),
        content: const Text(
          'Keluar dari halaman ini akan membuang perubahan pengaturan.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Tetap edit'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Buang perubahan'),
          ),
        ],
      ),
    );
    if (discard == true && mounted) {
      setState(() => dirty = false);
      return true;
    }
    return false;
  }

  Future<void> upload(String target, {int? bannerIndex}) async {
    if (!canEdit) return;
    if (target == 'banner' && bannerIndex == null && (banners?.length ?? 0) >= 5) return;
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: const Text('Pilih gambar'),
              leading: const Icon(Icons.photo_library_outlined),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
            ListTile(
              title: const Text('Ambil foto'),
              leading: const Icon(Icons.camera_alt_outlined),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final image = await ImagePicker().pickImage(
        source: source,
        maxWidth: 1800,
        maxHeight: 1800,
        imageQuality: 85,
      );
      if (image == null || !mounted) return;
      final bytes = await image.readAsBytes();
      if (bytes.length > 5 * 1024 * 1024)
        throw const FormatException('Maksimum 5 MB.');
      String mime;
      if (bytes.length > 2 && bytes[0] == 255 && bytes[1] == 216) {
        mime = 'image/jpeg';
      } else if (bytes.length > 7 && bytes[0] == 137 && bytes[1] == 80) {
        mime = 'image/png';
      } else if (bytes.length > 11 &&
          String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
          String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') {
        mime = 'image/webp';
      } else {
        throw const FormatException('Gunakan gambar JPG, PNG atau WebP.');
      }
      final media = await widget.appState.repository.uploadMediaBytes(
        storeId: storeId,
        bytes: bytes,
        mimeType: mime,
      );
      if (!mounted) return;
      if (target == 'banner' && bannerIndex == null) {
        // Require valid banner text before attaching the uploaded image.
        await editBanner(StoreBanner(image: media.url, title: ''));
        return;
      }
      setState(() {
        if (target == 'banner' && bannerIndex != null && banners != null &&
            bannerIndex < banners!.length) {
          banners![bannerIndex] = banners![bannerIndex].copyWith(image: media.url);
        }
        if (target == 'logo') logoUrl = media.url;
        if (target == 'hero') heroUrl = media.url;
        if (target == 'qris') qrisKey = media.key;
      });
      onDirty();
    } catch (e) {
      if (mounted)
        setState(
          () => error =
              'Gambar gagal diunggah. ${NsErrorMapper.toUserMessage(e)}',
        );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save() async {
    if (current == null || busy || widget.appState.isOffline) return;
    if (!form.currentState!.validate()) {
      setState(() => error = 'Periksa kolom yang ditandai di setiap bagian.');
      return;
    }
    final amount = int.tryParse(names['shipping']!.text),
        threshold = int.tryParse(names['threshold']!.text);
    if (names['name']!.text.trim().length < 2 ||
        amount == null ||
        amount < 0 ||
        threshold == null ||
        threshold < 0 ||
        threshold > 1000 ||
        !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(names['accent']!.text.trim()) ||
        (pickup && names['address']!.text.trim().isEmpty) ||
        (delivery && names['phone']!.text.trim().length < 8)) {
      setState(
        () => error =
            'Periksa nama toko, ongkir, warna (#RRGGBB), alamat pickup, kontak pengiriman, dan ambang stok.',
      );
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.appState.repository.saveSettings(
        storeId: storeId,
        settings: current!.copyWith(
          theme: theme,
          themeOptions: themeOptions,
          banners: banners,
          storeName: names['name']!.text.trim(),
          storeDescription: names['description']!.text,
          contactPhone: names['phone']!.text.trim(),
          pickupAddress: names['address']!.text,
          shippingFeeIdr: amount,
          pickupEnabled: pickup,
          deliveryEnabled: delivery,
          bankDetails: names['bank']!.text,
          policies: names['policies']!.text,
          heroTitle: names['hero']!.text,
          accent: names['accent']!.text,
          openingHours: names['hours']!.text,
          lowStockThreshold: threshold,
          logoUrl: logoUrl,
          heroImageUrl: heroUrl,
          qrisMediaKey: qrisKey,
          clearQris: qrisKey == null,
        ),
        role: widget.appState.activeRole,
      );
      if (!mounted) return;
      setState(() => dirty = false);
      widget.appState.setHasUnsavedFormDraft(false);
      await widget.appState.refreshStoresMetadata();
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Pengaturan tersimpan.')));
    } catch (e) {
      if (mounted) setState(() => error = NsErrorMapper.toUserMessage(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void selectTheme(StoreTheme value) {
    setState(() {
      theme = value;
      themeOptions = value.preset;
      names['accent']!.text = value.accent;
    });
    onDirty();
  }

  void updateThemeOptions({StorePhotoShape? photo, bool? dense, bool? motif}) {
    setState(() {
      theme = selectedTheme;
      themeOptions = StoreThemeOptions(
        photo: photo ?? selectedPhoto,
        compact: dense ?? compact,
        pattern: motif ?? pattern,
      );
    });
    onDirty();
  }

  Widget storefrontTheme() => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Tema etalase', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        const Text('Semua tema dapat dipakai untuk produk apa saja. Pilih gaya, lalu sesuaikan warnanya.'),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: StoreTheme.values.map((value) => ChoiceChip(
            avatar: CircleAvatar(
              backgroundColor: Color(int.parse(value.accent.substring(1), radix: 16) | 0xff000000),
            ),
            label: Text(value.label),
            selected: selectedTheme == value,
            onSelected: canEdit ? (selected) {
              if (selected && selectedTheme != value) selectTheme(value);
            } : null,
          )).toList(),
        ),
        const SizedBox(height: 8),
        Text('Cocok untuk: ${selectedTheme.suitableFor}'),
        const SizedBox(height: 16),
        DropdownButton<StorePhotoShape>(
          isExpanded: true,
          value: selectedPhoto,
          items: StorePhotoShape.values.map((shape) => DropdownMenuItem(
            value: shape,
            child: Text('Foto produk: ${shape.label}'),
          )).toList(),
          onChanged: canEdit ? (value) {
            if (value != null) updateThemeOptions(photo: value);
          } : null,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Jarak katalog rapat'),
          value: compact,
          onChanged: canEdit ? (value) => updateThemeOptions(dense: value) : null,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Motif latar'),
          value: pattern,
          onChanged: canEdit ? (value) => updateThemeOptions(motif: value) : null,
        ),
        TextButton(
          onPressed: canEdit ? () => selectTheme(selectedTheme) : null,
          child: const Text('Pulihkan gaya bawaan'),
        ),
      ],
    );

  Future<void> editBanner(StoreBanner banner, {int? index}) async {
    final bannerForm = GlobalKey<FormState>();
    var title = banner.title, label = banner.label, category = banner.category;
    final result = await showDialog<StoreBanner>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(index == null ? 'Tambah banner promo' : 'Edit banner promo'),
        scrollable: true,
        content: Form(
          key: bannerForm,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: title,
                maxLength: 60,
                decoration: const InputDecoration(labelText: 'Judul banner'),
                onChanged: (value) => title = value,
                validator: (value) => (value ?? '').trim().isEmpty ? 'Isi judul banner.' : null,
              ),
              TextFormField(
                initialValue: label,
                maxLength: 24,
                decoration: const InputDecoration(labelText: 'Label (opsional)'),
                onChanged: (value) => label = value,
              ),
              TextFormField(
                initialValue: category,
                maxLength: 80,
                decoration: const InputDecoration(
                  labelText: 'Kategori produk (opsional)',
                  helperText: 'Gunakan nama kategori yang sudah dipakai di katalog.',
                  helperMaxLines: 3,
                ),
                onChanged: (value) => category = value,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
          FilledButton(
            onPressed: () {
              if (!bannerForm.currentState!.validate()) return;
              Navigator.pop(ctx, banner.copyWith(title: title.trim(),
                label: label.trim(), category: category.trim()));
            },
            child: const Text('Simpan'),
          ),
        ],
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      banners ??= [];
      if (index != null) {
        banners![index] = result;
      } else if (banners!.length < 5) {
        banners!.add(result);
      }
    });
    onDirty();
  }

  void moveBanner(int from, int to) {
    if (!canEdit || banners == null || to < 0 || to >= banners!.length) return;
    setState(() {
      final value = banners!.removeAt(from);
      banners!.insert(to, value);
    });
    onDirty();
  }

  Widget bannerList() {
    final list = banners ?? const <StoreBanner>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Banner promo (${list.length}/5)', style: const TextStyle(fontWeight: FontWeight.w600)),
        const Text('Unggah gambar untuk banner yang dapat diurutkan. Gambar utama toko tetap disimpan.'),
        const SizedBox(height: 8),
        if (list.isEmpty) const Text('Belum ada banner promo.'),
        for (var i = 0; i < list.length; i++)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: Column(
              children: [
                ListTile(
                  leading: SizedBox(width: 56, height: 56, child: NsProductImage(
                    repository: widget.appState.repository, url: list[i].image, label: list[i].title,
                  )),
                  title: Text(list[i].title),
                  subtitle: Text([list[i].label, list[i].category].where((v) => v.isNotEmpty).join(' • ')),
                  trailing: PopupMenuButton<String>(
                    enabled: canEdit,
                    tooltip: 'Kelola banner',
                    onSelected: (action) {
                      if (action == 'edit') {
                        editBanner(list[i], index: i);
                      } else if (action == 'image') {
                        upload('banner', bannerIndex: i);
                      } else if (action == 'up') {
                        moveBanner(i, i - 1);
                      } else if (action == 'down') {
                        moveBanner(i, i + 1);
                      } else if (action == 'remove') {
                        setState(() => banners!.removeAt(i));
                        onDirty();
                      }
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(value: 'edit', child: Text('Edit judul dan kategori')),
                      const PopupMenuItem(value: 'image', child: Text('Ganti gambar')),
                      if (i > 0) const PopupMenuItem(value: 'up', child: Text('Geser ke atas')),
                      if (i + 1 < list.length) const PopupMenuItem(value: 'down', child: Text('Geser ke bawah')),
                      const PopupMenuItem(value: 'remove', child: Text('Hapus dari banner')),
                    ],
                  ),
                ),
              ],
            ),
          ),
        OutlinedButton.icon(
          onPressed: canEdit && list.length < 5 ? () => upload('banner') : null,
          icon: const Icon(Icons.add_photo_alternate_outlined),
          label: const Text('Tambah banner'),
        ),
      ],
    );
  }

  Widget field(String id, String label, {int lines = 1, TextInputType? type}) {
    const hints = {
      'name': 'Nalaro Batik',
      'description': 'Produk yang dijual dan ciri khas tokomu.',
      'phone': '081234567890',
      'address': 'Jalan, nomor, kelurahan, kecamatan, kota, kode pos',
      'shipping': '10000',
      'bank': 'BCA • 1234567890 • a.n. Nama Pemilik',
      'policies': 'Ketentuan pengiriman, penukaran, dan pengembalian barang.',
      'hero': 'Batik pilihan untuk harimu',
      'accent': '#FF154F',
      'hours': 'Senin–Sabtu, 08.00–17.00 WIB',
      'threshold': '5',
    };
    const helpers = {
      'phone': 'Nomor yang dapat dihubungi pembeli.',
      'shipping': 'Biaya tetap per pesanan melalui kurir toko.',
      'threshold':
          'Tampilkan peringatan jika stok tersedia sama dengan atau di bawah angka ini.',
      'accent': 'Kode warna enam digit, diawali #.',
      'bank': 'Nama bank, nomor rekening, dan nama pemilik rekening.',
      'policies': 'Minimal 20 karakter agar toko dapat diterbitkan.',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: TextFormField(
        controller: names[id],
        maxLines: lines,
        readOnly: busy || !widget.appState.activeRole.canManageSettings,
        keyboardType: type,
        textInputAction:
            lines == 1 ? TextInputAction.next : TextInputAction.newline,
        inputFormatters: type == TextInputType.number
            ? [FilteringTextInputFormatter.digitsOnly]
            : null,
        decoration: InputDecoration(
          labelText: label,
          hintText: hints[id],
          helperText: helpers[id],
        ),
        validator: (value) {
          final v = value?.trim() ?? '';
          if (id == 'name' && v.length < 2)
            return 'Nama toko minimal 2 karakter.';
          if (id == 'accent' && !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(v))
            return 'Contoh warna: #FF154F.';
          if (id == 'address' && pickup && v.isEmpty)
            return 'Isi alamat untuk ambil di tempat.';
          if (id == 'phone' && delivery && v.length < 8)
            return 'Isi nomor kontak pengiriman.';
          if (id == 'shipping' && (int.tryParse(v) == null || int.parse(v) < 0))
            return 'Isi biaya, atau 0 jika gratis.';
          if (id == 'threshold' &&
              (int.tryParse(v) == null || int.parse(v) > 1000))
            return 'Gunakan angka 0–1000.';
          return null;
        },
      ),
    );
  }

  Widget mediaTile(String title, String? url, String target) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: SizedBox(
          width: 56,
          height: 56,
          child: NsProductImage(
            repository: widget.appState.repository,
            url: url,
            label: title,
          ),
        ),
        title: Text(title),
        subtitle: Text(
          url == null ? 'Belum ditambahkan' : 'Ketuk foto untuk memperbesar',
        ),
        trailing: IconButton(
          tooltip: 'Ganti $title',
          icon: const Icon(Icons.upload_outlined),
          onPressed: canEdit ? () => upload(target) : null,
        ),
      );
  Widget section(String title, List<Widget> children) => Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: ExpansionTile(
          maintainState: true,
          initiallyExpanded: title == 'Identitas toko',
          title:
              Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          childrenPadding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          children: children,
        ),
      );
  @override
  Widget build(BuildContext context) => NsFormExitGuard(
        dirty: dirty,
        busy: busy,
        confirmExit: confirmExit,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Pengaturan toko'),
            leading:
                BackButton(onPressed: () => Navigator.of(context).maybePop()),
          ),
          bottomNavigationBar: SafeArea(
            minimum: const EdgeInsets.all(16),
            child: FilledButton(
              onPressed: dirty &&
                      !busy &&
                      !widget.appState.isOffline &&
                      widget.appState.activeRole.canManageSettings
                  ? save
                  : null,
              child: Text(busy ? 'Menyimpan...' : 'Simpan perubahan'),
            ),
          ),
          body: FutureBuilder<StoreSettings>(
            future: future,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done)
                return const Center(child: CircularProgressIndicator());
              if (snap.hasError)
                return Center(
                  child: Text('Pengaturan belum dapat dibuka: ${snap.error}'),
                );
              return Form(
                key: form,
                autovalidateMode: AutovalidateMode.onUserInteraction,
                child: ListView(
                  key: const Key('store-settings-scroll'),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
                  children: [
                    section('Identitas toko', [
                      field('name', 'Nama toko'),
                      field('description', 'Deskripsi', lines: 3),
                      field('phone', 'Kontak toko', type: TextInputType.phone),
                      field('hours', 'Jam operasional'),
                    ]),
                    section('Tampilan toko', [
                      storefrontTheme(),
                      const Divider(),
                      field('hero', 'Judul utama toko'),
                      field('accent', 'Warna toko (contoh #171715)'),
                      mediaTile('Logo toko', logoUrl, 'logo'),
                      mediaTile('Gambar utama toko', heroUrl, 'hero'),
                      const Divider(),
                      bannerList(),
                    ]),
                    section('Pengiriman', [
                      SwitchListTile(
                        title: const Text('Ambil di tempat'),
                        value: pickup,
                        onChanged: busy ||
                                !widget.appState.activeRole.canManageSettings
                            ? null
                            : (v) {
                                setState(() => pickup = v);
                                onDirty();
                              },
                      ),
                      SwitchListTile(
                        title: const Text('Kurir toko'),
                        value: delivery,
                        onChanged: busy ||
                                !widget.appState.activeRole.canManageSettings
                            ? null
                            : (v) {
                                setState(() => delivery = v);
                                onDirty();
                              },
                      ),
                      field('address', 'Alamat pengambilan', lines: 3),
                      field(
                        'shipping',
                        'Biaya pengiriman (Rp)',
                        type: TextInputType.number,
                      ),
                    ]),
                    section('Pembayaran', [
                      field('bank', 'Informasi rekening / transfer', lines: 3),
                      mediaTile(
                        'Gambar QRIS',
                        qrisKey == null ? null : '/api/media/$qrisKey',
                        'qris',
                      ),
                      if (qrisKey != null)
                        TextButton(
                          onPressed: busy ||
                                  !widget.appState.activeRole.canManageSettings
                              ? null
                              : () {
                                  setState(() => qrisKey = null);
                                  onDirty();
                                },
                          child: const Text('Hapus QRIS dari pengaturan'),
                        ),
                    ]),
                    section('Kebijakan dan lainnya', [
                      field('policies', 'Pengiriman dan pengembalian',
                          lines: 5),
                      field(
                        'threshold',
                        'Peringatan stok menipis',
                        type: TextInputType.number,
                      ),
                    ]),
                    const SizedBox(height: 12),
                    const Text(
                      'Domain dan status verifikasinya dikelola oleh dashboard Nalaro Store. Perubahan diterapkan setelah kamu menyimpannya.',
                    ),
                    if (error != null)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          error!,
                          style: const TextStyle(color: Colors.red),
                        ),
                      ),
                    const SizedBox(height: 24),
                  ],
                ),
              );
            },
          ),
        ),
      );
}

class StoreReadinessScreen extends StatefulWidget {
  const StoreReadinessScreen({super.key, required this.appState});
  final SellerAppState appState;
  @override
  State<StoreReadinessScreen> createState() => _StoreReadinessScreenState();
}

class _StoreReadinessScreenState extends State<StoreReadinessScreen> {
  late Future<({StoreSettings settings, List<Product> products})> future;
  bool busy = false;
  void load() {
    final id = widget.appState.activeStore!.id,
        store = widget.appState.activeStore!;
    future = () async {
      final settings = await widget.appState.repository.fetchSettings(
        storeId: id,
        store: store,
      );
      final products = await widget.appState.repository.fetchProducts(id);
      return (settings: settings, products: products);
    }();
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> publish(bool next) async {
    final allowed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(next ? 'Publikasikan toko?' : 'Jeda toko?'),
        content: Text(
          next
              ? 'Toko akan dapat dikunjungi pembeli setelah semua persyaratan diverifikasi server.'
              : 'Toko tidak lagi menerima pesanan baru selama dijeda.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Kembali'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(next ? 'Publikasikan' : 'Jeda toko'),
          ),
        ],
      ),
    );
    if (allowed != true || !mounted || widget.appState.isOffline) return;
    setState(() => busy = true);
    try {
      await widget.appState.repository.setStorePublished(
        storeId: widget.appState.activeStore!.id,
        publish: next,
        role: widget.appState.activeRole,
      );
      await widget.appState.refreshStoresMetadata();
      if (mounted) {
        setState(load);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Status toko diperbarui.')),
        );
      }
    } catch (e) {
      if (mounted) {
        if (e is ApiException &&
            e.isLockedEntitlement &&
            widget.appState.activeStore?.status != 'suspended') {
          context.push('/toko/billing');
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content: Text(
                    'Aktifkan paket sebelum menerbitkan toko. Pengaturan tetap tersimpan.')),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Server menolak perubahan: $e')),
          );
        }
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Kesiapan toko'),
          actions: [
            IconButton(
              tooltip: 'Muat ulang',
              icon: const Icon(Icons.refresh),
              onPressed: () => setState(load),
            ),
          ],
        ),
        body: FutureBuilder<({StoreSettings settings, List<Product> products})>(
          future: future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done)
              return const Center(child: CircularProgressIndicator());
            if (snap.hasError)
              return Center(
                child: Text('Kesiapan belum dapat dimuat: ${snap.error}'),
              );
            final d = snap.data!.settings, products = snap.data!.products;
            final checks = <String, bool>{
              'Ada produk aktif dengan stok': products.any(
                (p) => p.status == 'active' && p.totalAvailableStock > 0,
              ),
              'Rekening atau QRIS': d.hasPaymentConfigured,
              'Nomor kontak minimal 8 karakter':
                  d.contactPhone.trim().length >= 8,
              'Kebijakan toko minimal 20 karakter':
                  d.policies.trim().length >= 20,
              'Metode pengiriman atau pengambilan': d.hasFulfillmentConfigured,
              'Alamat pengambilan jika diaktifkan': d.hasValidPickupAddress,
              'Kontak pengiriman jika diaktifkan': d.hasValidDeliveryContact,
            };
            final ready = checks.values.every((v) => v);
            final published = widget.appState.activeStore?.isPublished ?? false;
            return ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text(
                  published
                      ? 'Toko sedang terbit'
                      : 'Siapkan toko sebelum terbit',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 12),
                for (final check in checks.entries)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      check.value
                          ? Icons.check_circle_outline
                          : Icons.error_outline,
                      color: check.value
                          ? Colors.green.shade700
                          : Colors.orange.shade700,
                    ),
                    title: Text(check.key),
                    onTap: check.value
                        ? null
                        : () => context.push(
                              check.key.contains('produk')
                                  ? '/produk'
                                  : '/toko/settings',
                            ),
                  ),
                const SizedBox(height: 8),
                const Text(
                  'Pemeriksaan ini membantu persiapan. Server tetap memverifikasi izin, kuota, dan kelayakan final.',
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: busy ||
                          widget.appState.isOffline ||
                          !widget.appState.activeRole.canManageSettings ||
                          (!published && !ready)
                      ? null
                      : () => publish(!published),
                  child: Text(
                    busy
                        ? 'Memproses...'
                        : published
                            ? 'Jeda publikasi'
                            : 'Publikasikan toko',
                  ),
                ),
              ],
            );
          },
        ),
      );
}

class CustomersScreen extends StatefulWidget {
  const CustomersScreen({super.key, required this.appState});
  final SellerAppState appState;
  @override
  State<CustomersScreen> createState() => _CustomersScreenState();
}

class _CustomersScreenState extends State<CustomersScreen> {
  final search = TextEditingController();
  List<CustomerSummary> customers = [];
  int page = 0, epoch = 0;
  bool busy = false, hasMore = true;
  String? error;
  String? storeId;
  @override
  void initState() {
    super.initState();
    reset();
    widget.appState.addListener(onState);
  }

  void onState() {
    if (widget.appState.activeStore?.id != storeId) reset();
  }

  void reset() {
    epoch++;
    storeId = widget.appState.activeStore?.id;
    customers = [];
    page = 0;
    busy = false;
    hasMore = true;
    error = null;
    if (mounted) setState(() {});
    load();
  }

  Future<void> load() async {
    if (!hasMore ||
        busy ||
        storeId == null ||
        !widget.appState.activeRole.canViewCustomersAndAnalytics) return;
    final current = storeId!, marker = epoch, nextPage = page + 1;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await widget.appState.repository.fetchCustomers(
        storeId: current,
        query: search.text.trim(),
        page: nextPage,
      );
      if (mounted && marker == epoch && current == storeId) {
        setState(() {
          customers = [...customers, ...result.customers];
          hasMore = result.hasMore;
          page = nextPage;
        });
      }
    } catch (e) {
      if (mounted && marker == epoch)
        setState(() => error = NsErrorMapper.toUserMessage(e));
    } finally {
      if (mounted && marker == epoch) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    widget.appState.removeListener(onState);
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Pelanggan')),
        body: !widget.appState.activeRole.canViewCustomersAndAnalytics
            ? const Center(
                child: Text('Akun ini tidak memiliki akses ke data pelanggan.'),
              )
            : RefreshIndicator(
                onRefresh: () async {
                  reset();
                },
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    TextField(
                      controller: search,
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        hintText: 'Cari nama, email, atau telepon',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: IconButton(
                          tooltip: 'Cari pelanggan',
                          icon: const Icon(Icons.arrow_forward),
                          onPressed: reset,
                        ),
                      ),
                      onSubmitted: (_) => reset(),
                    ),
                    const SizedBox(height: 16),
                    for (final item in customers) ...[
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(vertical: 4),
                        title: Text(item.name),
                        subtitle: Text(
                          '${item.ordersCount} pesanan • Terakhir ${NsFormatters.shortDate(item.lastOrderAt)}',
                        ),
                        trailing: Text(NsFormatters.rupiah(item.paidTotalIdr)),
                        onTap: () => showModalBottomSheet<void>(
                          context: context,
                          showDragHandle: true,
                          builder: (ctx) => SafeArea(
                            child: Padding(
                              padding: const EdgeInsets.all(20),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.name,
                                    style: Theme.of(ctx).textTheme.titleLarge,
                                  ),
                                  const SizedBox(height: 8),
                                  SelectableText(item.email),
                                  SelectableText(item.contactPhone),
                                  const SizedBox(height: 12),
                                  Text(
                                    '${item.ordersCount} pesanan • ${NsFormatters.rupiah(item.paidTotalIdr)} dibayar',
                                  ),
                                  const SizedBox(height: 12),
                                  const Text(
                                    'Informasi kontak hanya ditampilkan saat Anda membuka pelanggan ini.',
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      const Divider(height: 1),
                    ],
                    if (busy)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                    if (!busy && customers.isEmpty && error == null)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('Belum ada pelanggan yang sesuai.'),
                      ),
                    if (error != null)
                      ListTile(
                        title: const Text('Pelanggan belum dapat dimuat'),
                        subtitle: Text(error!),
                        trailing: IconButton(
                          icon: const Icon(Icons.refresh),
                          onPressed: load,
                        ),
                      ),
                    if (hasMore && customers.isNotEmpty)
                      TextButton(
                        onPressed: busy ? null : load,
                        child: const Text('Muat pelanggan lainnya'),
                      ),
                  ],
                ),
              ),
      );
}

class BillingScreen extends StatefulWidget {
  const BillingScreen({super.key, required this.appState});
  final SellerAppState appState;
  @override
  State<BillingScreen> createState() => _BillingScreenState();
}

class _BillingScreenState extends State<BillingScreen> {
  late Future<BillingBundle> future;
  bool choosing = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  void load() {
    future = widget.appState.repository.fetchBilling(
      widget.appState.activeStore!.id,
    );
  }

  String quotaLabel(PlanEntitlement feature) {
    if (!feature.allowed) return 'Tidak tersedia';
    if (feature.featureCode == 'storefront') return 'Tersedia';
    final value = feature.limitValue;
    if (value == null) return 'Tanpa batas';
    if (feature.featureCode == 'media_bytes')
      return '${(value / 1000000).toStringAsFixed(1)} MB / bulan';
    return '$value${feature.featureCode == 'orders' ? ' / bulan' : ' produk'}';
  }

  Future<void> choosePlan(PlanPrice price, String name) async {
    if (!widget.appState.activeRole.canChooseBillingPlan ||
        price.id == null ||
        choosing ||
        widget.appState.isOffline) return;
    final consent = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Pilih paket $name?'),
        scrollable: true,
        content: Text(
          'Harga ${NsFormatters.rupiah(price.amountIdr)} / ${NsStatusDictionary.label(price.billingInterval)}. Paket aktif setelah pembayaran diverifikasi admin. Jika ada paket atau akses pilot aktif, paket baru akan menggantikannya beserta seluruh fitur dan batas lama. Pemakaian bulan berjalan tetap tercatat. Biaya paket baru dibayar penuh, tanpa pengembalian otomatis sisa masa paket lama.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Kembali'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Lanjutkan'),
          ),
        ],
      ),
    );
    if (consent != true || !mounted) return;
    setState(() => choosing = true);
    try {
      await widget.appState.repository.selectSubscriptionPlan(
        storeId: widget.appState.activeStore!.id,
        planPriceId: price.id!,
        confirmReplace: true,
        role: widget.appState.activeRole,
      );
      if (mounted) {
        setState(load);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Tagihan dibuat. Bayar sesuai instruksi; paket aktif setelah admin memverifikasi pembayaran.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Paket belum dapat dipilih: $e')),
        );
    } finally {
      if (mounted) setState(() => choosing = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Langganan & tagihan'),
          actions: [
            IconButton(
              tooltip: 'Segarkan',
              icon: const Icon(Icons.refresh),
              onPressed: () => setState(load),
            ),
          ],
        ),
        body: FutureBuilder<BillingBundle>(
          future: future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done)
              return const Center(child: CircularProgressIndicator());
            if (snap.hasError)
              return Center(
                child: Text('Tagihan belum dapat dibuka: ${snap.error}'),
              );
            final d = snap.data!;
            final activeSubscriptions = d.subscriptions
                .where((sub) => sub.id == d.currentSubscriptionId)
                .toList();
            final pendingSubscriptions = d.subscriptions
                .where((sub) => sub.status == 'pending')
                .toList();
            return ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text(
                  'Langganan aktif',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                if (!d.accessAvailable)
                  const Card(
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: Text(
                        'Siapkan produk dan pengaturan toko terlebih dahulu. Untuk menerbitkan toko, pilih paket dan selesaikan pembayaran.',
                      ),
                    ),
                  ),
                if (d.pilotUntil != null && d.accessAvailable)
                  ListTile(
                    title: const Text('Akses pilot disetujui admin'),
                    subtitle: Text(
                      'Hingga ${NsFormatters.shortDate(d.pilotUntil!)}',
                    ),
                  ),
                if (activeSubscriptions.isEmpty && !d.accessAvailable)
                  const ListTile(title: Text('Belum ada langganan aktif.')),
                for (final sub in activeSubscriptions)
                  ListTile(
                    title: Text(sub.name),
                    subtitle: Text(
                      '${NsStatusDictionary.label(sub.status)} • ${NsStatusDictionary.label(sub.billingInterval)}',
                    ),
                    trailing:
                        Text(NsFormatters.shortDate(sub.currentPeriodEnd)),
                  ),
                for (final sub in pendingSubscriptions)
                  ListTile(
                    leading: const Icon(Icons.hourglass_top),
                    title: Text('Menunggu pembayaran: ${sub.name}'),
                    subtitle: const Text(
                      'Pilihan ini belum mengganti paket aktif. Ikuti instruksi pembayaran di bawah.',
                    ),
                  ),
                const SizedBox(height: 16),
                Text('Tagihan', style: Theme.of(context).textTheme.titleLarge),
                if (d.invoices.isEmpty)
                  const ListTile(title: Text('Belum ada tagihan.')),
                for (final invoice in d.invoices)
                  ListTile(
                    title: Text(invoice.invoiceNumber),
                    subtitle: Text(NsStatusDictionary.label(invoice.status)),
                    trailing: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(NsFormatters.rupiah(invoice.amountIdr)),
                        Text(
                          NsFormatters.shortDate(invoice.periodEnd),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                    onTap: () async {
                      await Clipboard.setData(
                        ClipboardData(text: invoice.invoiceNumber),
                      );
                      if (context.mounted)
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                              content: Text('Nomor tagihan disalin.')),
                        );
                    },
                  ),
                const SizedBox(height: 16),
                Text(
                  'Paket tersedia',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                if (d.publicPlans.isEmpty)
                  const ListTile(title: Text('Pilihan paket belum tersedia.')),
                for (final plan in d.publicPlans)
                  ExpansionTile(
                    title: Text(plan.name),
                    subtitle: Text(plan.description),
                    children: [
                      for (final feature in plan.entitlements)
                        ListTile(
                          dense: true,
                          title: Text(
                            NsStatusDictionary.label(feature.featureCode),
                          ),
                          subtitle: Text(quotaLabel(feature)),
                        ),
                      for (final price in plan.prices)
                        ListTile(
                          title: Text(NsFormatters.rupiah(price.amountIdr)),
                          subtitle: Text(
                            NsStatusDictionary.label(price.billingInterval),
                          ),
                          trailing:
                              widget.appState.activeRole.canChooseBillingPlan
                                  ? const Icon(Icons.chevron_right)
                                  : null,
                          enabled: !choosing &&
                              widget.appState.activeRole.canChooseBillingPlan &&
                              ![
                                ...activeSubscriptions,
                                ...pendingSubscriptions,
                              ].any((sub) => sub.planPriceId == price.id),
                          onTap: choosing ||
                                  [
                                    ...activeSubscriptions,
                                    ...pendingSubscriptions,
                                  ].any((sub) => sub.planPriceId == price.id)
                              ? null
                              : () => choosePlan(price, plan.name),
                        ),
                    ],
                  ),
                const SizedBox(height: 16),
                if (d.entitlements.isNotEmpty) ...[
                  Text(
                    'Batas paket aktif',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  for (final feature in d.entitlements)
                    ListTile(
                      title:
                          Text(NsStatusDictionary.label(feature.featureCode)),
                      subtitle: Text(quotaLabel(feature)),
                    ),
                  const SizedBox(height: 16),
                ],
                Text('Penggunaan',
                    style: Theme.of(context).textTheme.titleLarge),
                if (d.usage.isEmpty)
                  const ListTile(title: Text('Belum ada catatan penggunaan.')),
                for (final usage in d.usage)
                  ListTile(
                    title: Text(NsStatusDictionary.label(usage.featureCode)),
                    subtitle: Text(usage.periodKey),
                    trailing: Text(NsFormatters.number(usage.value)),
                  ),
                if (d.paymentInstructions.trim().isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text(
                    'Cara pembayaran',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  SelectableText(d.paymentInstructions),
                ],
              ],
            );
          },
        ),
      );
}

class AccountSecurityScreen extends StatefulWidget {
  const AccountSecurityScreen({super.key, required this.appState});
  final SellerAppState appState;
  @override
  State<AccountSecurityScreen> createState() => _AccountSecurityScreenState();
}

class _AccountSecurityScreenState extends State<AccountSecurityScreen> {
  final current = TextEditingController(), next = TextEditingController();
  String? message;
  bool busy = false;
  @override
  void dispose() {
    current.dispose();
    next.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Keamanan akun')),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(widget.appState.user?.email ?? ''),
            const SizedBox(height: 20),
            TextField(
              controller: current,
              obscureText: true,
              autofillHints: const [AutofillHints.password],
              textInputAction: TextInputAction.next,
              decoration:
                  const InputDecoration(labelText: 'Kata sandi saat ini'),
            ),
            const SizedBox(height: 18),
            TextField(
              controller: next,
              obscureText: true,
              autofillHints: const [AutofillHints.newPassword],
              decoration: const InputDecoration(
                labelText: 'Kata sandi baru',
                helperText:
                    'Minimal 8 karakter, huruf besar, huruf kecil, dan angka.',
              ),
            ),
            const SizedBox(height: 20),
            if (message != null) Text(message!),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setState(() => busy = true);
                      try {
                        await widget.appState.repository.changePassword(
                          currentPassword: current.text,
                          newPassword: next.text,
                        );
                        await widget.appState.signOut();
                      } catch (e) {
                        if (mounted)
                          setState(
                              () => message = NsErrorMapper.toUserMessage(e));
                      } finally {
                        if (mounted) setState(() => busy = false);
                      }
                    },
              child: const Text('Ganti kata sandi'),
            ),
          ],
        ),
      );
}

class NotificationsScreen extends StatelessWidget {
  const NotificationsScreen({super.key, required this.appState});
  final SellerAppState appState;
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Notifikasi')),
        body: ListView(
          children: [
            if (appState.repository.getNotificationsForUser().isEmpty)
              const ListTile(
                title: Text('Belum ada notifikasi'),
                subtitle: Text(
                  'Pembaruan pesanan dapat dilihat melalui tab Pesanan.',
                ),
              ),
            ...appState.repository.getNotificationsForUser().map(
                  (n) =>
                      ListTile(title: Text(n.title), subtitle: Text(n.summary)),
                ),
          ],
        ),
      );
}
