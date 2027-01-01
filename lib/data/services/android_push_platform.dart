import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'push_service.dart';

const _channel = AndroidNotificationChannel(
  'seller_operations_v1',
  'Notifikasi toko',
  description: 'Pembaruan operasional Nalaro Seller Center.',
  importance: Importance.high,
);

Future<void> _initializeLocal(
  FlutterLocalNotificationsPlugin plugin, {
  void Function(NotificationResponse)? onTap,
}) async {
  await plugin.initialize(
    const InitializationSettings(
      android: AndroidInitializationSettings('ic_stat_nalaro'),
    ),
    onDidReceiveNotificationResponse: onTap,
  );
  await plugin
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(_channel);
}

Future<void> _showLocal(
  FlutterLocalNotificationsPlugin plugin,
  SellerPushMessage message,
) => plugin.show(
  message.notificationId,
  message.notificationTitle,
  message.notificationBody,
  const NotificationDetails(
    android: AndroidNotificationDetails(
      'seller_operations_v1',
      'Notifikasi toko',
      channelDescription: 'Pembaruan operasional Nalaro Seller Center.',
      importance: Importance.high,
      priority: Priority.high,
      visibility: NotificationVisibility.private,
      icon: 'ic_stat_nalaro',
    ),
  ),
  payload: jsonEncode(message.toData()),
);

/// FCM must deliver data-only messages on Android. This top-level handler
/// creates a local notification only for the current local registration.
@pragma('vm:entry-point')
Future<void> nalaroSellerBackgroundMessage(RemoteMessage raw) async {
  // A notification payload bypasses local authorization in Android's native
  // SDK, so the backend must use data-only payloads. Avoid duplicating one.
  if (raw.notification != null) return;
  final message = SellerPushMessage.fromData(raw.data);
  if (message == null) return;
  try {
    DartPluginRegistrant.ensureInitialized();
    await Firebase.initializeApp();
    final store = PreferencesSellerPushStore();
    final marker = await store.read();
    if (marker == null || !marker.permits(message)) return;
    final local = FlutterLocalNotificationsPlugin();
    await _initializeLocal(local);
    await displayAllowedSellerPush(
      message: message,
      store: store,
      show: (value) => _showLocal(local, value),
      cancel: local.cancel,
    );
  } catch (_) {
    // Optional push must not crash a background process or log tokens/data.
  }
}

class AndroidSellerPushPlatform implements SellerPushPlatform {
  final _local = FlutterLocalNotificationsPlugin();
  final _taps = StreamController<SellerPushMessage>.broadcast();
  FirebaseMessaging? _messaging;
  StreamSubscription<RemoteMessage>? _remoteTaps;
  bool _initialized = false;

  @override
  Future<bool> initialize() async {
    if (!Platform.isAndroid) return false;
    if (_initialized) return true;
    try {
      // FirebaseInitProvider reads the native Android resource at process
      // startup, including when a data-only message starts a background isolate.
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(nalaroSellerBackgroundMessage);
      _messaging = FirebaseMessaging.instance;
      await _initializeLocal(_local, onTap: (response) {
        final message = SellerPushMessage.fromPayload(response.payload);
        if (message != null && !_taps.isClosed) _taps.add(message);
      });
      _remoteTaps = FirebaseMessaging.onMessageOpenedApp.listen((raw) {
        final message = SellerPushMessage.fromData(raw.data);
        if (message != null && !_taps.isClosed) _taps.add(message);
      });
      _initialized = true;
      return true;
    } catch (_) {
      // The normal Seller Center works even without native Firebase resources.
      return false;
    }
  }

  @override
  Future<bool> permissionGranted() async {
    if (!_initialized) return false;
    final settings = await _messaging!.getNotificationSettings();
    return settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
  }

  @override
  Future<bool> requestPermission() async {
    if (!_initialized) return false;
    final result = await _messaging!.requestPermission();
    return result.authorizationStatus == AuthorizationStatus.authorized ||
        result.authorizationStatus == AuthorizationStatus.provisional;
  }

  @override
  Future<String?> token() async {
    if (!_initialized) return null;
    await _messaging!.setAutoInitEnabled(true);
    return _messaging!.getToken();
  }

  @override
  Stream<String> get tokenRefresh =>
      _messaging?.onTokenRefresh ?? const Stream.empty();

  @override
  Stream<SellerPushMessage> get foregroundMessages => FirebaseMessaging.onMessage
      .where((raw) => raw.notification == null)
      .map((raw) => SellerPushMessage.fromData(raw.data))
      .where((message) => message != null)
      .cast<SellerPushMessage>();

  @override
  Stream<SellerPushMessage> get taps => _taps.stream;

  @override
  Future<SellerPushMessage?> initialTap() async {
    if (!_initialized) return null;
    final local = await _local.getNotificationAppLaunchDetails();
    if (local?.didNotificationLaunchApp == true) {
      return SellerPushMessage.fromPayload(local?.notificationResponse?.payload);
    }
    final remote = await _messaging!.getInitialMessage();
    return remote == null ? null : SellerPushMessage.fromData(remote.data);
  }

  @override
  Future<void> show(SellerPushMessage message) => _showLocal(_local, message);

  @override
  Future<void> cancel(int id) => _local.cancel(id);

  @override
  Future<void> cancelAll() async {
    if (_initialized) await _local.cancelAll();
  }

  @override
  Future<void> revokeToken() async {
    if (!_initialized) return;
    try {
      await _messaging!.setAutoInitEnabled(false).timeout(const Duration(seconds: 5));
    } finally {
      await _messaging!.deleteToken().timeout(const Duration(seconds: 5));
    }
  }

  @override
  Future<void> dispose() async {
    await _remoteTaps?.cancel();
    await _taps.close();
  }
}
