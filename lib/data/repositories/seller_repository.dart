import 'dart:typed_data';

import '../../core/errors/api_exception.dart';
import '../../core/config/slug_utils.dart';
import '../../domain/models/seller_models.dart';
import '../services/firebase_auth_service.dart';
import '../services/local_draft_service.dart';
import '../services/push_service.dart';
import '../services/seller_api_service.dart';

/// Coordinates Firebase authentication and Cloudflare merchant APIs.
/// All authenticated merchant operations are server-authorized; store roles
/// passed by UI widgets are never treated as an authorization boundary.
class SellerRepository {
  SellerRepository({
    FirebaseAuthService? authService,
    SellerApiService? apiService,
    LocalDraftService? draftService,
  })  : _auth = authService ?? FirebaseAuthService(),
        _api = apiService ?? SellerApiService(),
        _drafts = draftService ?? LocalDraftService();

  final FirebaseAuthService _auth;
  final SellerApiService _api;
  final LocalDraftService _drafts;
  final _mediaCache = <String, Future<Uint8List>>{};
  void clearMediaCache() => _mediaCache.clear();
  Future<Uint8List> fetchMediaBytes(
    String source, {
    bool refresh = false,
  }) async {
    final uri = _api.resolveMediaUri(source);
    final private = _api.isPrivateMedia(uri);
    final cacheKey = '${_currentUser?.id ?? "anonymous"}:$uri';
    if (refresh) _mediaCache.remove(cacheKey);
    final existing = _mediaCache[cacheKey];
    if (existing != null) return existing;
    if (_mediaCache.length >= 12) _mediaCache.remove(_mediaCache.keys.first);
    final request = () async {
      return _api.fetchMediaBytes(
        uri: uri,
        bearerToken: private ? await _validBearerToken() : null,
      );
    }();
    _mediaCache[cacheKey] = request;
    try {
      return await request;
    } catch (_) {
      _mediaCache.remove(cacheKey);
      rethrow;
    }
  }

  FirebaseSession? _session;
  UserIdentity? _currentUser;
  int _sessionEpoch = 0;
  Future<FirebaseSession>? _refreshInFlight;
  Future<void> _sessionWrites = Future<void>.value();
  Future<void> _persistSession(FirebaseSession session, int epoch) {
    final next = _sessionWrites.then((_) async {
      if (epoch == _sessionEpoch)
        await _drafts.saveSessionJson(session.toJson());
    });
    _sessionWrites = next.catchError((Object _) {});
    return next;
  }
  Future<void> _clearPersistedSession() {
    final next = _sessionWrites.then((_) => _drafts.clearSession());
    _sessionWrites = next.catchError((Object _) {});
    return next;
  }

  void _checkSession(int epoch) {
    if (epoch != _sessionEpoch)
      throw const ApiException(
        message: 'Akun berubah. Muat ulang data akun aktif.',
        statusCode: 401,
      );
  }

  void _checkIdentity(FirebaseSession session, UserIdentity user) {
    if (session.email.toLowerCase() != user.email.toLowerCase())
      throw const ApiException(
        message: 'Identitas sesi tidak sesuai. Masuk kembali.',
        statusCode: 401,
      );
  }

  UserIdentity? get currentUser => _currentUser;
  FirebaseSession? get currentSession => _session;
  LocalDraftService get drafts => _drafts;

  /// Optional push cleanup hook. The captured original JWT is never persisted
  /// by the push subsystem and can revoke the old installation before logout.
  Future<void> Function(String? userId, String? bearerToken)? onPushSessionEnding;

  Future<void> _endPushSession() async {
    try {
      await onPushSessionEnding?.call(_currentUser?.id, _session?.idToken);
    } catch (_) {
      // A failed network revoke must not prevent logout.
    }
  }

  Future<bool> pushAvailable() => _api.fetchPushCapabilities();

  Future<void> registerPushInstallation({
    required String userId,
    required String installationId,
    required String token,
  }) async {
    final epoch = _sessionEpoch;
    if (_currentUser?.id != userId || _currentUser?.verified != true) {
      throw const ApiException(message: 'Masuk kembali untuk mengaktifkan notifikasi.', statusCode: 401);
    }
    final bearer = await _validBearerToken();
    _checkSession(epoch);
    await _api.registerPushInstallation(bearerToken: bearer, installationId: installationId, token: token);
    _checkSession(epoch);
  }

  Future<void> unregisterPushInstallation({
    required String userId,
    required String installationId,
  }) async {
    final epoch = _sessionEpoch;
    if (_currentUser?.id != userId) return;
    final bearer = await _validBearerToken();
    _checkSession(epoch);
    await _api.unregisterPushInstallation(bearerToken: bearer, installationId: installationId);
  }

  Future<void> unregisterPushInstallationWithBearer(String bearer, String installationId) =>
      _api.unregisterPushInstallation(bearerToken: bearer, installationId: installationId);

  Future<UserIdentity?> restoreSession() async {
    final epoch = ++_sessionEpoch;
    final saved = await _drafts.loadSessionJson();
    _checkSession(epoch);
    if (saved == null) return null;
    try {
      var session = FirebaseSession.fromJson(saved);
      if (session.isExpired) {
        session = await _auth.refreshSession(session);
        _checkSession(epoch);
        await _persistSession(session, epoch);
      }
      final user = await _api.fetchCurrentUser(session.idToken);
      _checkSession(epoch);
      if (user == null) {
        await signOut();
        return null;
      }
      _checkIdentity(session, user);
      _session = session;
      _currentUser = user;
      return user;
    } catch (_) {
      if (epoch == _sessionEpoch) await signOut();
      return null;
    }
  }

  Future<UserIdentity> signIn({
    required String email,
    required String password,
  }) async {
    final pushCleanup = _session == null ? Future<void>.value() : _endPushSession();
    final epoch = ++_sessionEpoch;
    _session = null;
    _currentUser = null;
    clearMediaCache();
    clearNotifications();
    await _clearPersistedSession();
    await pushCleanup;
    _checkSession(epoch);
    final session = await _auth.signInWithPassword(
      email: email.trim().toLowerCase(),
      password: password,
    );
    _checkSession(epoch);
    final user = await _api.fetchCurrentUser(session.idToken);
    _checkSession(epoch);
    if (user == null) {
      throw const ApiException(
        message: 'Akun belum tersedia di server.',
        statusCode: 503,
      );
    }
    _checkIdentity(session, user);
    _session = session;
    _currentUser = user;
    await _persistSession(session, epoch);
    _checkSession(epoch);
    return user;
  }

  Future<UserIdentity> register({
    required String email,
    required String password,
  }) async {
    final pushCleanup = _session == null ? Future<void>.value() : _endPushSession();
    final epoch = ++_sessionEpoch;
    _session=null;_currentUser=null;clearMediaCache();clearNotifications();
    await _clearPersistedSession();
    await pushCleanup;
    _checkSession(epoch);
    final session = await _auth.signUpWithPassword(
      email: email.trim().toLowerCase(),
      password: password,
    );
    _checkSession(epoch);
    final user = UserIdentity(
      id: session.uid,
      email: session.email,
      verified: session.emailVerified,
      admin: false,
    );
    _session = session;
    _currentUser = user;
    await _persistSession(session, epoch);
    _checkSession(epoch);
    // Account creation already succeeded. Do not lose the session or tell the
    // seller to register again when Firebase's separate mail request fails.
    // The verification screen always allows a resend.
    try {
      await _auth.sendEmailVerification(session.idToken);
    } catch (_) {
      // A timeout may also mean Firebase already accepted the email request.
    }
    _checkSession(epoch);
    return user;
  }

  Future<void> resendVerificationEmail() async {
    final token = await _validBearerToken();
    await _auth.sendEmailVerification(token);
  }

  Future<UserIdentity?> refreshVerificationStatus() async {
    final epoch = _sessionEpoch;
    final current = _session;
    if (current == null) return null;
    final session = await _auth.refreshSession(current);
    _checkSession(epoch);
    _session = session;
    await _persistSession(session, epoch);
    _checkSession(epoch);
    final remoteUser = await _api.fetchCurrentUser(session.idToken);
    _checkSession(epoch);
    if (remoteUser != null) _checkIdentity(session, remoteUser);
    final updated = remoteUser ??
        UserIdentity(
          id: session.uid,
          email: session.email,
          verified: session.emailVerified,
          admin: false,
        );
    _currentUser = updated;
    return updated;
  }

  Future<void> sendPasswordReset(String email) =>
      _auth.sendPasswordResetEmail(email.trim());

  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final email = _currentUser?.email ?? '';
    if (!FirebaseAuthService.isPasswordPolicySatisfied(newPassword)) {
      throw const ApiException(
        message: 'Kata sandi tidak memenuhi kebijakan.',
        statusCode: 400,
      );
    }
    await _auth.updatePassword(
      email: email,
      currentPassword: currentPassword,
      newPassword: newPassword,
    );
    await signOut();
  }

  Future<void> signOut() async {
    final pushCleanup = _endPushSession();
    _sessionEpoch++;
    _refreshInFlight = null;
    clearMediaCache();
    _session = null;
    _currentUser = null;
    _notifications = const [];
    _notificationStore = null;
    await Future.wait([_clearPersistedSession(), pushCleanup]);
  }

  Future<String> _validBearerToken() async {
    final session = _session;
    if (session == null) {
      throw const ApiException(
        message: 'Sesi berakhir. Silakan masuk kembali.',
        statusCode: 401,
      );
    }
    if (!session.isExpired) return session.idToken;
    final epoch = _sessionEpoch;
    final request = _refreshInFlight ??= _auth.refreshSession(session);
    FirebaseSession refreshed;
    try {
      refreshed = await request;
    } finally {
      if (identical(_refreshInFlight, request)) _refreshInFlight = null;
    }
    _checkSession(epoch);
    _session = refreshed;
    await _persistSession(refreshed, epoch);
    _checkSession(epoch);
    return refreshed.idToken;
  }

  Future<List<MerchantStore>> fetchStores() async {
    final epoch = _sessionEpoch;
    final result = await _api.fetchStores(await _validBearerToken());
    _checkSession(epoch);
    return result;
  }

  Future<bool> checkSlugAvailable(String slug) async {
    if (!NsSlugUtils.isValid(slug)) return false;
    return _api.checkSlugAvailability(
      bearerToken: await _validBearerToken(),
      slug: slug,
    );
  }

  Future<MerchantStore> createStore({
    required String name,
    required String slug,
    String description = '',
  }) async {
    final safeSlug = NsSlugUtils.normalize(slug);
    final validation = NsSlugUtils.validate(safeSlug, entityLabel: 'Link toko');
    if (validation != null)
      throw ApiException(message: validation, statusCode: 400);
    final token = await _validBearerToken();
    final id = await _api.createStore(
      bearerToken: token,
      name: name.trim(),
      slug: safeSlug,
    );
    final stores = await _api.fetchStores(token);
    return stores.where((store) => store.id == id).firstOrNull ??
        MerchantStore(
          id: id,
          slug: safeSlug,
          name: name.trim(),
          status: 'draft',
          description: description.trim(),
          role: 'owner',
        );
  }

  Future<StoreOverview> fetchOverview(String storeId) async => _api
      .fetchOverview(bearerToken: await _validBearerToken(), storeId: storeId);

  Future<({List<OrderModel> orders, bool hasMore})> fetchOrders({
    required String storeId,
    String status = 'all',
    String query = '',
    int page = 1,
    String? fromDate,
    String? toDate,
  }) async =>
      _api.fetchOrders(
        bearerToken: await _validBearerToken(),
        storeId: storeId,
        status: status,
        query: query,
        page: page,
        fromDate: fromDate,
        toDate: toDate,
      );

  Future<OrderDetailBundle> fetchOrderDetail({
    required String storeId,
    required String orderId,
  }) async =>
      _api.fetchOrderDetail(
        bearerToken: await _validBearerToken(),
        storeId: storeId,
        orderId: orderId,
      );

  Future<void> reviewOrderPayment({
    required String storeId,
    required String orderId,
    required String decision,
    required StoreRole role,
    String note = '',
  }) async {
    if (!role.canVerifyPayment) {
      throw const ApiException(
        message: 'Tidak memiliki izin memverifikasi pembayaran.',
        statusCode: 403,
      );
    }
    await _api.reviewOrderPayment(
      bearerToken: await _validBearerToken(),
      storeId: storeId,
      orderId: orderId,
      decision: decision,
      note: note,
      idempotencyKey: 'payment:$storeId:$orderId:$decision',
    );
  }

  Future<void> updateOrderFulfillment({
    required String storeId,
    required String orderId,
    required String nextStatus,
    required StoreRole role,
    String reference = '',
  }) async {
    if (!role.canProcessFulfillment) {
      throw const ApiException(
        message: 'Tidak memiliki izin memperbarui pengiriman.',
        statusCode: 403,
      );
    }
    await _api.updateOrderFulfillment(
      bearerToken: await _validBearerToken(),
      storeId: storeId,
      orderId: orderId,
      status: nextStatus,
      reference: reference,
      idempotencyKey: 'fulfillment:$storeId:$orderId:$nextStatus',
    );
  }

  Future<void> cancelOrder({
    required String storeId,
    required String orderId,
    required StoreRole role,
  }) async {
    if (!role.canCancelOrder) {
      throw const ApiException(
        message: 'Tidak memiliki izin membatalkan pesanan.',
        statusCode: 403,
      );
    }
    await _api.cancelOrder(
      bearerToken: await _validBearerToken(),
      storeId: storeId,
      orderId: orderId,
      idempotencyKey: 'cancel:$storeId:$orderId',
    );
  }

  Future<List<Product>> fetchProducts(String storeId) async {
    final products = <Product>[];
    for (var page=1; page<=10000; page++) {
      final result = await fetchProductPage(storeId,page:page);
      products.addAll(result.products);
      if (!result.hasMore || result.products.isEmpty) break;
    }
    return products;
  }

  Future<ProductPage> fetchProductPage(String storeId, {int page = 1, String query = '', String category = '', String status = 'all', String stock = 'all'}) async =>
    _api.fetchProductPage(bearerToken: await _validBearerToken(), storeId: storeId, page: page, query: query, category: category, status: status, stock: stock);

  /// Search by a SKU/name hint when available. Resolve exact product identity
  /// from paged data, including direct links and renamed products.
  Future<Product?> fetchProductById(String storeId, String productId, {String query = ''}) async {
    Future<Product?> find(String q) async {
      for (var page = 1; page <= 10000; page++) {
        final result = await fetchProductPage(storeId, page: page, query: q);
        final match = result.products.where((p) => p.id == productId).firstOrNull;
        if (match != null) return match;
        if (!result.hasMore || result.products.isEmpty) break;
      }
      return null;
    }
    final hint = query.trim();
    final hinted = hint.isEmpty ? null : await find(hint);
    return hinted ?? (await find(''));
  }

  Future<Product> saveProduct({
    required String storeId,
    required Product product,
    required bool isUpdate,
    required StoreRole role,
  }) async {
    if (!role.canManageCatalog) {
      throw const ApiException(
        message: 'Tidak memiliki izin mengelola katalog.',
        statusCode: 403,
      );
    }
    final slug = NsSlugUtils.normalize(product.slug);
    final validation = NsSlugUtils.validate(slug, entityLabel: 'Link produk');
    if (validation != null)
      throw ApiException(message: validation, statusCode: 400);
    final updated = product.copyWith(slug: slug);
    final skus =
        updated.variants.map((v) => v.sku.trim().toUpperCase()).toList();
    if (skus.any((s) => s.isEmpty) || skus.toSet().length != skus.length) {
      throw const ApiException(
        message: 'SKU tidak boleh kosong atau duplikat.',
        statusCode: 400,
      );
    }
    if (updated.variants.any((v) => v.stockQty < v.reservedQty)) {
      throw const ApiException(
        message: 'Stok tidak boleh di bawah jumlah yang dipesan.',
        statusCode: 409,
      );
    }
    final id = await _api.saveProduct(
      bearerToken: await _validBearerToken(),
      storeId: storeId,
      product: updated,
      isUpdate: isUpdate,
    );
    return Product(
      id: id,
      slug: updated.slug,
      name: updated.name,
      description: updated.description,
      priceIdr: updated.priceIdr,
      category: updated.category,
      primaryImageUrl: updated.primaryImageUrl,
      gallery: updated.gallery,
      status: updated.status,
      variants: updated.variants,
      variantGroups: updated.variantGroups,
      categoryIcon: updated.categoryIcon,
    );
  }

  Future<void> archiveProduct({
    required String storeId,
    required String productId,
    required StoreRole role,
  }) async {
    if (!role.canManageCatalog) {
      throw const ApiException(
        message: 'Tidak memiliki izin mengarsipkan produk.',
        statusCode: 403,
      );
    }
    await _api.archiveProduct(
      bearerToken: await _validBearerToken(),
      storeId: storeId,
      productId: productId,
    );
  }

  Future<void> adjustVariantStock({
    required String storeId,
    required String productId,
    required String variantSku,
    required int expectedOldStockQty,
    required int newStockQty,
    required String reason,
    required StoreRole role,
  }) async {
    if (!role.canManageCatalog) {
      throw const ApiException(
        message: 'Tidak memiliki izin mengubah stok.',
        statusCode: 403,
      );
    }
    final product = await fetchProductById(storeId, productId, query: variantSku);
    if (product == null) {
      throw const ApiException(
        message: 'Produk tidak ditemukan.',
        statusCode: 404,
      );
    }
    final variant =
        product.variants.where((v) => v.sku == variantSku).firstOrNull;
    if (variant == null) {
      throw const ApiException(
        message: 'Varian tidak ditemukan.',
        statusCode: 404,
      );
    }
    if (variant.stockQty != expectedOldStockQty ||
        newStockQty < variant.reservedQty) {
      throw const ApiException(
        message: 'Stok berubah atau di bawah jumlah reservasi.',
        statusCode: 409,
      );
    }
    final revised = product.variants
        .map((v) => v.sku == variantSku ? v.copyWith(stockQty: newStockQty) : v)
        .toList();
    await saveProduct(
      storeId: storeId,
      product: product.copyWith(variants: revised),
      isUpdate: true,
      role: role,
    );
  }

  Future<List<InventoryMovement>> fetchInventoryLedger(String storeId) async =>
      _api.fetchInventoryLedger(
        bearerToken: await _validBearerToken(),
        storeId: storeId,
      );

  Future<InventoryPage> fetchInventoryPage(String storeId, {int page = 1, String query = ''}) async =>
      _api.fetchInventoryPage(bearerToken: await _validBearerToken(), storeId: storeId, page: page, query: query);

  Future<SalesAnalyticsBundle> fetchAnalytics({
    required String storeId,
    required String fromDate,
    required String toDate,
    String timezone = 'Asia/Jakarta',
  }) async =>
      _api.fetchAnalytics(
        bearerToken: await _validBearerToken(),
        storeId: storeId,
        fromDate: fromDate,
        toDate: toDate,
        timezone: timezone,
      );

  Future<({List<CustomerSummary> customers, bool hasMore})> fetchCustomers({
    required String storeId,
    String query = '',
    int page = 1,
  }) async =>
      _api.fetchCustomers(
        bearerToken: await _validBearerToken(),
        storeId: storeId,
        query: query,
        page: page,
      );

  Future<StoreSettings> fetchSettings({
    required String storeId,
    required MerchantStore store,
  }) async =>
      _api.fetchSettings(
        bearerToken: await _validBearerToken(),
        storeId: storeId,
        store: store,
      );

  Future<void> saveSettings({
    required String storeId,
    required StoreSettings settings,
    required StoreRole role,
  }) async {
    if (!role.canManageSettings) {
      throw const ApiException(
        message: 'Tidak memiliki izin mengubah pengaturan.',
        statusCode: 403,
      );
    }
    await _api.saveSettings(
      bearerToken: await _validBearerToken(),
      storeId: storeId,
      settings: settings,
    );
  }

  Future<void> setStorePublished({
    required String storeId,
    required bool publish,
    required StoreRole role,
  }) async {
    if (!role.canManageSettings) {
      throw const ApiException(
        message: 'Tidak memiliki izin publikasi toko.',
        statusCode: 403,
      );
    }
    await _api.setStorePublished(
      bearerToken: await _validBearerToken(),
      storeId: storeId,
      publish: publish,
    );
  }

  Future<BillingBundle> fetchBilling(String storeId) async => _api.fetchBilling(
        bearerToken: await _validBearerToken(),
        storeId: storeId,
      );

  Future<void> selectSubscriptionPlan({
    required String storeId,
    required String planPriceId,
    required StoreRole role,
    bool confirmReplace = false,
  }) async {
    if (!role.canChooseBillingPlan) {
      throw const ApiException(
        message: 'Hanya pemilik yang dapat memilih paket.',
        statusCode: 403,
      );
    }
    await _api.selectSubscriptionPlan(
      bearerToken: await _validBearerToken(),
      storeId: storeId,
      planPriceId: planPriceId,
      confirmReplace: confirmReplace,
    );
  }

  Future<String> exportCsv({
    required String storeId,
    required String resource,
    required StoreRole role,
  }) async {
    if (!role.canViewCustomersAndAnalytics) {
      throw const ApiException(
        message: 'Tidak memiliki izin ekspor.',
        statusCode: 403,
      );
    }
    return _api.exportCsv(
      bearerToken: await _validBearerToken(),
      storeId: storeId,
      resource: resource,
    );
  }

  Future<({String key, String url})> uploadMediaBytes({
    required String storeId,
    required Uint8List bytes,
    required String mimeType,
  }) async {
    if (bytes.lengthInBytes > 5 * 1024 * 1024) {
      throw const ApiException(
        message: 'Ukuran foto terlalu besar.',
        statusCode: 413,
      );
    }
    return _api.uploadMedia(
      bearerToken: await _validBearerToken(),
      storeId: storeId,
      bytes: bytes,
      mimeType: mimeType,
    );
  }

  List<SellerNotification> _notifications = const [];
  String? _notificationStore;
  int _notificationEpoch = 0;
  List<SellerNotification> getNotificationsForUser() => _notifications;
  Future<List<SellerNotification>> fetchNotifications(String sid) async {
    final epoch = _sessionEpoch;
    final notificationEpoch = ++_notificationEpoch;
    final j = await _api.workspaceResource(
      bearerToken: await _validBearerToken(),
      storeId: sid,
      resource: 'notifications',
    );
    _checkSession(epoch);
    final result = jsonRecords(j['notifications'])
        .map(
          (n) => SellerNotification(
            id: n['key'].toString(),
            storeId: sid,
            storeName: '',
            eventType: (n['route'] ?? '').toString(),
            title: (n['title'] ?? '').toString(),
            summary: (n['body'] ?? '').toString(),
            resourceType: (n['route'] ?? '').toString(),
            resourceId: '',
            createdAt: (n['created_at'] ?? '').toString(),
            isRead: n['is_read'] == true,
          ),
        )
        .toList();
    if (notificationEpoch == _notificationEpoch) {
      _notificationStore = sid;
      _notifications = result;
    }
    return result;
  }

  void clearNotifications() {
    _notificationEpoch++;
    _notifications = const [];
    _notificationStore = null;
  }

  Future<void> markNotificationRead(String notificationId) async {
    final epoch=_sessionEpoch;
    final sid = _notificationStore;
    if (sid == null) return;
    await _api.workspaceResource(
      bearerToken: await _validBearerToken(),
      storeId: sid,
      resource: 'notifications/read',
      method: 'POST',
      body: {
        'keys': [notificationId],
      },
    );
    if (_notificationStore == sid && epoch==_sessionEpoch)
      _notifications = _notifications
          .map((n) => n.id == notificationId ? n.copyWith(isRead: true) : n)
          .toList();
  }

  Future<void> markAllNotificationsRead() async {
    final epoch=_sessionEpoch;
    final keys=_notifications.map((n)=>n.id).toSet();
    final sid = _notificationStore;
    if (sid == null) return;
    await _api.workspaceResource(
      bearerToken: await _validBearerToken(),
      storeId: sid,
      resource: 'notifications/read',
      method: 'POST',
      body: {'keys': keys.toList()},
    );
    if (_notificationStore == sid && epoch==_sessionEpoch)
      _notifications =
          _notifications.map((n) => keys.contains(n.id)?n.copyWith(isRead: true):n).toList();
  }

  Future<ResponsibleProfile> fetchResponsibleProfile(String sid) async {
    final j = await _api.workspaceResource(
      bearerToken: await _validBearerToken(),
      storeId: sid,
      resource: 'profile',
    );
    return ResponsibleProfile.fromJson(
      (j['profile'] as Map<String, dynamic>?) ?? {},
    );
  }

  Future<void> saveResponsibleProfile(
    String sid,
    ResponsibleProfile profile,
  ) async =>
      _api.workspaceResource(
        bearerToken: await _validBearerToken(),
        storeId: sid,
        resource: 'profile',
        method: 'PUT',
        body: profile.toJson(),
      );
  Future<List<CustomerConversation>> fetchConversations(String sid) async {
    final j = await _api.workspaceResource(
      bearerToken: await _validBearerToken(),
      storeId: sid,
      resource: 'conversations',
    );
    return jsonRecords(j['conversations'])
        .map(CustomerConversation.fromJson)
        .toList();
  }

  Future<ChatMessagesBundle> fetchChatMessages(
    String sid,
    String cid, {
    String? before,
  }) async =>
      ChatMessagesBundle.fromJson(
        await _api.workspaceResource(
          bearerToken: await _validBearerToken(),
          storeId: sid,
          resource: 'conversations/$cid',
          query: before == null ? null : {'before': before},
        ),
      );
  Future<void> sendChatMessage(
    String sid,
    String cid,
    String text,
    String clientId,
  ) async =>
      _api.workspaceResource(
        bearerToken: await _validBearerToken(),
        storeId: sid,
        resource: 'conversations/$cid',
        method: 'POST',
        body: {'body': text, 'client_message_id': clientId},
      );
  Future<void> markChatRead(String sid, String cid, String messageId) async =>
      _api.workspaceResource(
        bearerToken: await _validBearerToken(),
        storeId: sid,
        resource: 'conversations/$cid/read',
        method: 'POST',
        body: {'last_message_id': messageId},
      );
}


/// Keeps the push coordinator testable without exposing auth tokens to it
/// during normal registration.
class RepositorySellerPushBackend implements SellerPushBackend {
  RepositorySellerPushBackend(this.repository);
  final SellerRepository repository;

  @override
  Future<bool> capabilities() => repository.pushAvailable();
  @override
  Future<void> register({required String userId, required String installationId, required String token}) =>
      repository.registerPushInstallation(userId: userId, installationId: installationId, token: token);
  @override
  Future<void> unregister({required String userId, required String installationId}) =>
      repository.unregisterPushInstallation(userId: userId, installationId: installationId);
}
