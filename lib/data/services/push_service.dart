import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// Deliberately narrow, non-URL message contract. Never show or navigate to
/// arbitrary data supplied by a sender. Sensitive content is fetched in-app
/// by the authenticated API, not stored in FCM or Android notifications.
class SellerPushMessage {
  const SellerPushMessage({
    required this.eventId,
    required this.installationId,
    required this.storeId,
    required this.route,
  });

  static const locations = {
    'orders': '/pesanan',
    'chat': '/chat',
    'inventory': '/produk?tab=stock',
    'billing': '/toko/billing',
    'notifications': '/notifications',
  };

  static final _boundedId = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');
  static final _uuid = RegExp(
    r'^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$',
  );

  final String eventId, installationId, storeId, route;

  String get location => locations[route]!;
  // Identify the category without displaying any backend-supplied copy,
  // customer details, amounts, SKU or order identifiers on the lock screen.
  String get notificationTitle => switch (route) {
    'orders' => 'Pembaruan pesanan',
    'chat' => 'Pesan pelanggan',
    'inventory' => 'Stok menipis',
    'billing' => 'Pembaruan tagihan',
    _ => 'Notifikasi toko',
  };
  String get notificationBody => 'Buka Nalaro Seller untuk memeriksanya.';
  // Stable event identifier replaces a repeated delivery instead of creating
  // duplicate cards in the Android notification shade.
  int get notificationId {
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode(eventId)) {
      hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
    }
    return hash & 0x7fffffff;
  }

  Map<String, String> toData() => {
    'audience': 'seller',
    'eventId': eventId,
    'installationId': installationId,
    'storeId': storeId,
    'route': route,
  };

  static SellerPushMessage? fromData(Map<String, dynamic> data) {
    final eventId = data['eventId'],
        installationId = data['installationId'],
        storeId = data['storeId'],
        route = data['route'];
    if (data['audience'] != 'seller' ||
        eventId is! String || !_boundedId.hasMatch(eventId) ||
        installationId is! String || !_uuid.hasMatch(installationId) ||
        storeId is! String || !_boundedId.hasMatch(storeId) ||
        route is! String || !locations.containsKey(route)) {
      return null;
    }
    return SellerPushMessage(
      eventId: eventId,
      installationId: installationId,
      storeId: storeId,
      route: route,
    );
  }

  static SellerPushMessage? fromPayload(String? payload) {
    if (payload == null || payload.length > 2048) return null;
    try {
      final data = jsonDecode(payload);
      return data is Map<String, dynamic> ? fromData(data) : null;
    } catch (_) {
      return null;
    }
  }
}

String createPushInstallationId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// A single atomic local authorization marker. It is written only after a
/// successful authenticated backend registration, and deleted on logout or
/// opt-out. Tokens and JWTs are never persisted here.
class SellerPushRegistration {
  SellerPushRegistration({
    required this.userId,
    required this.installationId,
    required Set<String> storeIds,
  }) : storeIds = Set.unmodifiable(storeIds);

  final String userId, installationId;
  final Set<String> storeIds;

  bool permits(SellerPushMessage message) =>
      message.installationId == installationId && storeIds.contains(message.storeId);

  Map<String, dynamic> toJson() => {
    'userId': userId,
    'installationId': installationId,
    'storeIds': storeIds.toList(),
  };

  static SellerPushRegistration? decode(String? raw) {
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic>) return null;
      final userId = data['userId'], installationId = data['installationId'];
      final stores = data['storeIds'];
      if (userId is! String || userId.isEmpty ||
          installationId is! String || !SellerPushMessage._uuid.hasMatch(installationId) ||
          stores is! List || stores.isEmpty ||
          stores.any((value) => value is! String || !SellerPushMessage._boundedId.hasMatch(value))) return null;
      return SellerPushRegistration(userId: userId, installationId: installationId, storeIds: stores.cast<String>().toSet());
    } catch (_) {
      return null;
    }
  }
}

abstract interface class SellerPushStore {
  Future<SellerPushRegistration?> read();
  Future<void> write(SellerPushRegistration registration);
  Future<void> clear();
}

/// SharedPreferencesAsync intentionally bypasses the per-isolate cache so a
/// Firebase background isolate sees the latest logout/opt-out marker.
class PreferencesSellerPushStore implements SellerPushStore {
  PreferencesSellerPushStore({SharedPreferencesAsync? preferences})
      : _preferences = preferences ?? SharedPreferencesAsync();

  static const _key = 'nalaro.seller.push.registration.v1';
  final SharedPreferencesAsync _preferences;

  @override
  Future<SellerPushRegistration?> read() async =>
      SellerPushRegistration.decode(await _preferences.getString(_key));

  @override
  Future<void> write(SellerPushRegistration registration) =>
      _preferences.setString(_key, jsonEncode(registration.toJson()));

  @override
  Future<void> clear() => _preferences.remove(_key);
}

abstract interface class SellerPushPlatform {
  Future<bool> initialize();
  Future<bool> permissionGranted();
  Future<bool> requestPermission();
  Future<String?> token();
  Stream<String> get tokenRefresh;
  Stream<SellerPushMessage> get foregroundMessages;
  Stream<SellerPushMessage> get taps;
  Future<SellerPushMessage?> initialTap();
  Future<void> show(SellerPushMessage message);
  Future<void> cancel(int id);
  Future<void> cancelAll();
  Future<void> revokeToken();
  Future<void> dispose();
}

abstract interface class SellerPushBackend {
  Future<bool> capabilities();
  Future<void> register({
    required String userId,
    required String installationId,
    required String token,
  });
  Future<void> unregister({
    required String userId,
    required String installationId,
  });
}

/// Used independently by the foreground and Firebase background isolates.
/// Check again after showing: a concurrent local logout can otherwise leave a
/// stale generic toast/card visible in the notification shade.
Future<void> displayAllowedSellerPush({
  required SellerPushMessage message,
  required SellerPushStore store,
  required Future<void> Function(SellerPushMessage) show,
  required Future<void> Function(int) cancel,
}) async {
  final marker = await store.read();
  if (marker == null || !marker.permits(message)) return;
  await show(message);
  final current = await store.read();
  if (current == null || current.userId != marker.userId || !current.permits(message)) {
    await cancel(message.notificationId);
  }
}
