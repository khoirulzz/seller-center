import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nalaro_seller_center/data/services/push_service.dart';
import 'package:nalaro_seller_center/ui/features/engagement/push_settings_panel.dart';
import 'package:nalaro_seller_center/ui/state/seller_push_controller.dart';

const existingId = '12345678-1234-4123-8123-123456789abc';
const tokenA = 'test-device-token-not-real-a';
const tokenB = 'test-device-token-not-real-b';

SellerPushMessage message({
  String installationId = existingId,
  String storeId = 'shop-a',
  String eventId = 'event-a',
  String route = 'orders',
}) => SellerPushMessage(
  eventId: eventId, installationId: installationId, storeId: storeId, route: route,
);

class MemoryPushStore implements SellerPushStore {
  SellerPushRegistration? value;
  @override
  Future<SellerPushRegistration?> read() async => value;
  @override
  Future<void> write(SellerPushRegistration registration) async => value = registration;
  @override
  Future<void> clear() async => value = null;
}

class FakePlatform implements SellerPushPlatform {
  bool ready = true, permitted = false, allowRequest = true;
  String? currentToken = tokenA;
  int requests = 0, tokenReads = 0, revoked = 0, cancelAllCalls = 0;
  final shown = <String>[], canceled = <int>[];
  SellerPushMessage? launchTap;
  final refreshes = StreamController<String>.broadcast(sync: true);
  final foreground = StreamController<SellerPushMessage>.broadcast(sync: true);
  final opened = StreamController<SellerPushMessage>.broadcast(sync: true);
  @override
  Future<bool> initialize() async => ready;
  @override
  Future<bool> permissionGranted() async => permitted;
  @override
  Future<bool> requestPermission() async {
    requests++;
    permitted = allowRequest;
    return permitted;
  }
  @override
  Future<String?> token() async { tokenReads++; return currentToken; }
  @override
  Stream<String> get tokenRefresh => refreshes.stream;
  @override
  Stream<SellerPushMessage> get foregroundMessages => foreground.stream;
  @override
  Stream<SellerPushMessage> get taps => opened.stream;
  @override
  Future<SellerPushMessage?> initialTap() async => launchTap;
  @override
  Future<void> show(SellerPushMessage value) async { shown.add(value.eventId); }
  @override
  Future<void> cancel(int id) async { canceled.add(id); }
  @override
  Future<void> cancelAll() async { cancelAllCalls++; }
  @override
  Future<void> revokeToken() async { revoked++; }
  @override
  Future<void> dispose() async {
    await refreshes.close();
    await foreground.close();
    await opened.close();
  }
}

class FakeBackend implements SellerPushBackend {
  bool enabled = true, failRegister = false, failCapabilities = false;
  final registrations = <({String userId, String installationId, String token})>[];
  final removals = <({String userId, String installationId})>[];
  Completer<void>? pendingRegister;
  Completer<void>? registerStarted;
  @override
  Future<bool> capabilities() async {
    if (failCapabilities) throw StateError('offline');
    return enabled;
  }
  @override
  Future<void> register({required String userId, required String installationId, required String token}) async {
    registrations.add((userId: userId, installationId: installationId, token: token));
    registerStarted?.complete();
    if (pendingRegister != null) await pendingRegister!.future;
    if (failRegister) throw StateError('offline');
  }
  @override
  Future<void> unregister({required String userId, required String installationId}) async {
    removals.add((userId: userId, installationId: installationId));
  }
}

class Fixture {
  Fixture() {
    controller = SellerPushController(
      platform: platform, backend: backend, store: store,
      onOpen: (user, msg) async { opens.add((user, msg.location)); },
      onForeground: (user, msg) async { received.add(msg.eventId); },
    );
  }
  final platform = FakePlatform();
  final backend = FakeBackend();
  final store = MemoryPushStore();
  final opens = <(String, String)>[];
  final received = <String>[];
  late final SellerPushController controller;
  Future<void> start({String user = 'seller-a', Set<String> stores = const {'shop-a'}}) async {
    controller.setSession(SellerPushSession(user, stores));
    await controller.start();
    await controller.refresh();
  }
  Future<void> settle() async {
    await Future<void>.delayed(Duration.zero);
    await controller.refresh();
    await Future<void>.delayed(Duration.zero);
  }
  void dispose() => controller.dispose();
}

void main() {
  test('envelope rejects buyer events, unknown routes, path injection and wrong installation format', () {
    final valid = message().toData();
    expect(SellerPushMessage.fromData(valid)?.location, '/pesanan');
    for (final patch in [
      {'audience':'buyer'}, {'route':'https://example.test'}, {'route':'orders/../admin'},
      {'installationId':'bad'}, {'storeId':'x/../y'}, {'eventId':''},
    ]) {
      expect(SellerPushMessage.fromData({...valid, ...patch}), isNull);
    }
    expect(SellerPushMessage.fromPayload('not json'), isNull);
    expect(message(route:'inventory').location, '/produk?tab=stock');
    expect(message(eventId:'event-a').notificationId, message(eventId:'event-a').notificationId);
    expect(createPushInstallationId(), matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
    expect(createPushInstallationId(), isNot(createPushInstallationId()));
  });

  test('local notification copy identifies route and ignores raw customer data', () {
    const titles = {
      'orders': 'Pembaruan pesanan',
      'chat': 'Pesan pelanggan',
      'inventory': 'Stok menipis',
      'billing': 'Pembaruan tagihan',
      'notifications': 'Notifikasi toko',
    };
    for (final entry in titles.entries) {
      final parsed = SellerPushMessage.fromData({
        ...message(route:entry.key).toData(),
        'title':'raw customer name', 'body':'private order amount', 'resourceId':'private-resource',
      })!;
      expect(parsed.notificationTitle, entry.value);
      expect(parsed.notificationBody,'Buka Nalaro Seller untuk memeriksanya.');
      expect(parsed.toData().keys, isNot(contains('resourceId')));
      expect(parsed.toData().keys, isNot(contains('title')));
    }
  });

  test('background display needs current installation and store, including logout race', () async {
    final store = MemoryPushStore();
    final shown = <int>[], canceled = <int>[];
    Future<void> show(SellerPushMessage event) async { shown.add(event.notificationId); }
    Future<void> cancel(int id) async { canceled.add(id); }
    await displayAllowedSellerPush(message: message(), store: store, show: show, cancel: cancel);
    expect(shown, isEmpty);
    await store.write(SellerPushRegistration(userId:'seller-a', installationId:existingId, storeIds:{'shop-a'}));
    await displayAllowedSellerPush(message: message(storeId:'shop-b'), store: store, show:show, cancel:cancel);
    expect(shown, isEmpty);
    await displayAllowedSellerPush(message: message(installationId:createPushInstallationId()), store:store, show:show, cancel:cancel);
    expect(shown, isEmpty);
    await displayAllowedSellerPush(message: message(), store:store, show:(event) async {
      await show(event);
      await store.clear();
    }, cancel:cancel);
    expect(shown, [message().notificationId]);
    expect(canceled, [message().notificationId]);
  });

  test('disabled capability or missing native config never requests permission/token', () async {
    final a = Fixture()..backend.enabled = false;
    addTearDown(a.dispose);
    await a.start();
    await a.controller.enable();
    expect(a.controller.status, SellerPushStatus.unavailable);
    expect(a.platform.requests, 0);
    expect(a.platform.tokenReads, 0);
    expect(a.backend.registrations, isEmpty);

    final b = Fixture()..platform.ready = false;
    addTearDown(b.dispose);
    await b.start();
    await b.controller.enable();
    expect(b.controller.status, SellerPushStatus.unavailable);
    expect(b.backend.registrations, isEmpty);
  });

  test('explicit opt in is required and permission denial creates no registration', () async {
    final fixture = Fixture()..platform.allowRequest = false;
    addTearDown(fixture.dispose);
    await fixture.start();
    expect(fixture.controller.status, SellerPushStatus.available);
    expect(fixture.platform.requests, 0);
    await fixture.controller.enable();
    expect(fixture.controller.status, SellerPushStatus.permissionDenied);
    expect(fixture.platform.tokenReads, 0);
    expect(fixture.backend.registrations, isEmpty);
    expect(fixture.store.value, isNull);
  });

  test('opt in registers once, token changes refresh the same installation, taps scoped', () async {
    final f = Fixture();
    addTearDown(f.dispose);
    await f.start();
    await f.controller.enable();
    expect(f.controller.status, SellerPushStatus.active);
    final id = f.store.value!.installationId;
    expect(f.backend.registrations.single.installationId, id);
    await f.controller.refresh();
    expect(f.backend.registrations, hasLength(1));
    f.platform.currentToken = tokenB;
    f.platform.refreshes.add(tokenB);
    await f.settle();
    expect(f.backend.registrations, hasLength(2));
    expect(f.backend.registrations.last.installationId, id);
    expect(f.backend.registrations.last.token, tokenB);

    f.platform.foreground.add(message(installationId: id, eventId:'valid-foreground'));
    f.platform.foreground.add(message(installationId: id, storeId:'shop-b', eventId:'forbidden-foreground'));
    f.platform.opened.add(message(installationId:existingId, eventId:'wrong-install'));
    f.platform.opened.add(message(installationId:id, storeId:'shop-b', eventId:'wrong-shop'));
    f.platform.opened.add(message(installationId:id, eventId:'valid-tap', route:'chat'));
    f.platform.opened.add(message(installationId:id, eventId:'valid-tap', route:'chat'));
    await f.settle();
    expect(f.platform.shown, ['valid-foreground']);
    expect(f.received, ['valid-foreground']);
    expect(f.opens, [('seller-a','/chat')]);
  });

  test('failed registration never sets approval marker and retry keeps installation', () async {
    final f = Fixture()..backend.failRegister = true;
    addTearDown(f.dispose);
    await f.start();
    await f.controller.enable();
    expect(f.controller.status, SellerPushStatus.retry);
    expect(f.store.value, isNull);
    final firstId = f.backend.registrations.single.installationId;
    f.backend.failRegister = false;
    await f.controller.refresh();
    expect(f.controller.status, SellerPushStatus.active);
    expect(f.store.value!.installationId, firstId);
  });

  test('account change during registration cannot restore old marker; new user rotates ID', () async {
    final f = Fixture();
    addTearDown(f.dispose);
    await f.start();
    f.backend.pendingRegister = Completer<void>();
    f.backend.registerStarted = Completer<void>();
    final enabling = f.controller.enable();
    await f.backend.registerStarted!.future;
    final oldId = f.backend.registrations.single.installationId;
    final removed = <String>[];
    final logout = f.controller.endSession(ownerId:'seller-a', revoke:(id) async { removed.add(id); });
    f.backend.pendingRegister!.complete();
    await enabling;
    await logout;
    expect(f.store.value, isNull);
    expect(removed, [oldId]);
    expect(f.platform.revoked, 1);

    f.backend.pendingRegister = null;
    f.backend.registerStarted = null;
    f.controller.setSession(SellerPushSession('seller-b', {'shop-a'}));
    await f.controller.refresh();
    expect(f.controller.status, SellerPushStatus.available);
    await f.controller.enable();
    expect(f.store.value!.userId, 'seller-b');
    expect(f.store.value!.installationId, isNot(oldId));
    f.platform.foreground.add(message(installationId:oldId, eventId:'old-event'));
    f.platform.opened.add(message(installationId:oldId, eventId:'old-tap'));
    await f.settle();
    expect(f.platform.shown, isEmpty);
    expect(f.opens, isEmpty);
  });

  test('permission revocation and backend capability removal deactivate existing registration', () async {
    final f = Fixture();
    addTearDown(f.dispose);
    await f.start();
    await f.controller.enable();
    final id = f.store.value!.installationId;
    f.platform.permitted = false;
    await f.controller.refresh();
    expect(f.controller.status, SellerPushStatus.permissionDenied);
    expect(f.store.value, isNull);
    expect(f.backend.removals.single.installationId, id);
    expect(f.platform.revoked, 1);

    f.platform.permitted = true;
    await f.controller.enable();
    expect(f.store.value, isNotNull);
    f.backend.enabled = false;
    await f.controller.refresh();
    expect(f.controller.status, SellerPushStatus.unavailable);
    expect(f.store.value, isNull);
    expect(f.platform.revoked, 2);
  });

  test('cold start waits for verified session and respects changed store membership', () async {
    final f = Fixture();
    addTearDown(f.dispose);
    f.platform.permitted = true;
    f.platform.launchTap = message();
    await f.store.write(SellerPushRegistration(userId:'seller-a', installationId:existingId, storeIds:{'shop-a','shop-b'}));
    await f.controller.start();
    expect(f.opens, isEmpty);
    expect(f.backend.registrations, isEmpty);
    f.controller.setSession(SellerPushSession('seller-a', {'shop-a'}));
    await f.controller.refresh();
    expect(f.opens, [('seller-a','/pesanan')]);
    expect(f.store.value!.installationId, existingId);
    expect(f.store.value!.storeIds, {'shop-a'});
    f.platform.foreground.add(message(storeId:'shop-b', eventId:'removed-shop'));
    await f.settle();
    expect(f.platform.shown, isEmpty);
  });

  testWidgets('permission panel is compact and explicit on a narrow phone', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = Fixture();
    addTearDown(f.dispose);
    await f.start();
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner:false,
      home: Scaffold(body: SellerPushSettingsPanel(controller:f.controller)),
    ));
    expect(find.text('Aktifkan'), findsOneWidget);
    await tester.tap(find.text('Aktifkan'));
    await tester.pumpAndSettle();
    expect(find.text('Nonaktifkan'), findsOneWidget);
    await tester.tap(find.text('Nonaktifkan'));
    await tester.pumpAndSettle();
    expect(find.text('Aktifkan'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
