import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../data/services/push_service.dart';

enum SellerPushStatus {
  checking,
  unavailable,
  available,
  active,
  permissionDenied,
  retry,
}

class SellerPushSession {
  SellerPushSession(this.userId, Set<String> storeIds)
      : storeIds = Set.unmodifiable(storeIds);
  final String userId;
  final Set<String> storeIds;
}

typedef PushRevoker = Future<void> Function(String installationId);
typedef PushOpen = Future<void> Function(String userId, SellerPushMessage message);

/// Keeps push opt-in and registration independent of the normal app session.
/// A generation check and serial queue prevent a late registration/token
/// refresh from reactivating a signed-out device.
class SellerPushController extends ChangeNotifier {
  SellerPushController({
    required this.platform,
    required this.backend,
    required this.store,
    this.onOpen,
    this.onForeground,
  });

  final SellerPushPlatform platform;
  final SellerPushBackend backend;
  final SellerPushStore store;
  PushOpen? onOpen, onForeground;

  SellerPushSession? _session;
  SellerPushRegistration? _registration;
  SellerPushStatus _status = SellerPushStatus.checking;
  bool _sessionKnown = false, _platformReady = false, _started = false,
      _disposed = false, _wanted = false, _capable = false;
  int _generation = 0;
  String? _candidateId, _candidateOwner, _lastToken;
  SellerPushMessage? _pendingTap;
  DateTime? _registeredAt;
  Future<void> _tail = Future.value();
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _seenTapEvents = <String>{};

  SellerPushStatus get status => _status;
  bool get optedIn => _wanted;
  bool get locallySupported => _platformReady;

  bool _current(int generation, String userId) =>
      !_disposed && generation == _generation && _session?.userId == userId;

  void _setStatus(SellerPushStatus value) {
    if (_disposed || _status == value) return;
    _status = value;
    notifyListeners();
  }

  Future<void> _enqueue(Future<void> Function() work) {
    final next = _tail.then((_) async {
      if (!_disposed) await work();
    });
    _tail = next.catchError((Object _) {});
    return next;
  }

  Future<void> start() {
    if (_started) return _tail;
    _started = true;
    return _enqueue(() async {
      try {
        _registration = await store.read();
        _platformReady = await platform.initialize();
        if (!_platformReady) {
          await _quiet(store.clear);
          _registration = null;
          _setStatus(SellerPushStatus.unavailable);
          return;
        }
        _subscriptions.addAll([
          platform.tokenRefresh.listen((token) {
            if (_wanted) _scheduleSync(refreshedToken: token);
          }, onError: (Object _) {}),
          platform.foregroundMessages.listen((message) {
            unawaited(_foreground(message));
          }, onError: (Object _) {}),
          platform.taps.listen((message) {
            unawaited(_tap(message));
          }, onError: (Object _) {}),
        ]);
        _pendingTap = await platform.initialTap();
        if (_sessionKnown && _session == null) {
          await _quiet(platform.revokeToken);
          await _quiet(platform.cancelAll);
        }
        await _reconcile(_generation);
      } catch (_) {
        _setStatus(SellerPushStatus.unavailable);
      }
    });
  }

  /// Pass no identity only after auth restoration completed. During splash,
  /// keep the persisted marker until the authenticated session is known.
  void setSession(SellerPushSession? session) {
    final old = _session;
    if (_sessionKnown && old?.userId == session?.userId &&
        setEquals(old?.storeIds, session?.storeIds)) return;
    if (session == null) {
      // A signed-out/invalid restored session must never keep a local marker.
      unawaited(endSession(ownerId: old?.userId));
      return;
    }
    if (old != null && old.userId != session.userId) {
      // Defensive direct identity transition. Normal logout uses a captured
      // JWT from the repository, but this also serializes local token cleanup.
      unawaited(endSession(ownerId: old.userId));
    }
    _sessionKnown = true;
    _session = session;
    _generation++;
    if (old?.userId != session.userId) {
      _wanted = false;
      _lastToken = null;
      _registeredAt = null;
    }
    _scheduleSync();
  }

  Future<void> refresh() => _scheduleSync();

  Future<void> _scheduleSync({String? refreshedToken}) {
    final generation = _generation;
    return _enqueue(() => _reconcile(generation, refreshedToken: refreshedToken));
  }

  Future<void> enable() {
    final generation = _generation, identity = _session;
    if (identity == null || !_platformReady) return Future.value();
    return _enqueue(() async {
      if (!_current(generation, identity.userId)) return;
      _setStatus(SellerPushStatus.checking);
      try {
        _capable = await backend.capabilities();
        if (!_current(generation, identity.userId)) return;
        if (!_capable) {
          await _dropActive(identity.userId);
          if (!_current(generation, identity.userId)) return;
          _setStatus(SellerPushStatus.unavailable);
          return;
        }
        final allowed = await platform.permissionGranted() ||
            await platform.requestPermission();
        if (!_current(generation, identity.userId)) return;
        if (!allowed) {
          _setStatus(SellerPushStatus.permissionDenied);
          return;
        }
        _wanted = true;
        await _reconcile(generation);
      } catch (_) {
        if (_current(generation, identity.userId)) {
          _setStatus(SellerPushStatus.retry);
        }
      }
    });
  }

  Future<void> disable() {
    final owner = _session?.userId;
    if (owner == null) return Future.value();
    return _invalidate(
      ownerId: owner,
      revoke: (id) => backend.unregister(userId: owner, installationId: id),
      keepSession: true,
    );
  }

  /// Called by the repository before it discards the original bearer token.
  /// A captured JWT may revoke the old installation even after the local
  /// session epoch changes. FCM tokens are not needed for DELETE.
  Future<void> endSession({PushRevoker? revoke, String? ownerId}) {
    final owner = ownerId ?? _session?.userId ?? _registration?.userId;
    return _invalidate(ownerId: owner, revoke: revoke, keepSession: false);
  }

  Future<void> _invalidate({
    required String? ownerId,
    required PushRevoker? revoke,
    required bool keepSession,
  }) {
    if (_disposed) return Future.value();
    final generation = ++_generation;
    final registered = _registration;
    final candidateId = _candidateOwner == ownerId ? _candidateId : null;
    _registration = null;
    _candidateId = null;
    _candidateOwner = null;
    _lastToken = null;
    _registeredAt = null;
    _wanted = false;
    _pendingTap = null;
    _seenTapEvents.clear();
    if (!keepSession) {
      _sessionKnown = true;
      _session = null;
    }
    _setStatus(SellerPushStatus.checking);

    // Remove the marker immediately, even if an old backend POST is still
    // awaiting a response. The serial cleanup repeats the removal in case a
    // preceding marker write raced with logout.
    final immediate = () async {
      SellerPushRegistration? persisted;
      try {
        persisted = await store.read();
        await store.clear();
      } catch (_) {
        // Still attempt revocation and clear the notification shade.
      }
      return persisted;
    }();
    unawaited(_quiet(platform.cancelAll));
    return _enqueue(() async {
      final persisted = await immediate;
      await _quiet(store.clear);
      final ids = <String>{
        if (candidateId != null) candidateId,
        if (registered != null && registered.userId == ownerId) registered.installationId,
        if (persisted != null && persisted.userId == ownerId) persisted.installationId,
      };
      // Best effort with bounded network waits; sign-out must still work offline.
      if (revoke != null) {
        for (final id in ids) {
          await _quiet(() => revoke(id).timeout(const Duration(seconds: 5)));
        }
      }
      await _quiet(platform.revokeToken);
      await _quiet(platform.cancelAll);
      if (!_disposed && generation == _generation) {
        _setStatus(_platformReady && _capable && keepSession
            ? SellerPushStatus.available
            : SellerPushStatus.unavailable);
      }
    });
  }

  Future<void> _quiet(Future<void> Function() task) async {
    try {
      await task();
    } catch (_) {
      // Do not expose device tokens, account details or internal SDK messages.
    }
  }

  Future<void> _reconcile(int generation, {String? refreshedToken}) async {
    final identity = _session;
    if (!_platformReady || !_sessionKnown || identity == null ||
        !_current(generation, identity.userId)) return;
    if (_registration != null && _registration!.userId != identity.userId) {
      // The persisted installation belonged to a different/expired account.
      // No bearer token for that account is available; rotate locally.
      await _quiet(store.clear);
      await _quiet(platform.cancelAll);
      await _quiet(platform.revokeToken);
      _registration = null;
      _candidateId = null;
      _candidateOwner = null;
      _lastToken = null;
      _registeredAt = null;
      if (!_current(generation, identity.userId)) return;
    }
    if (_registration != null) {
      _wanted = true;
      // Membership is authoritative from the verified current login. Exclude
      // a revoked store from background notification display immediately.
      if (!setEquals(_registration!.storeIds, identity.storeIds)) {
        final updated = SellerPushRegistration(
          userId: identity.userId,
          installationId: _registration!.installationId,
          storeIds: identity.storeIds,
        );
        try {
          await store.write(updated);
          _registration = updated;
        } catch (_) {
          await _quiet(store.clear);
          _registration = null;
        }
        if (!_current(generation, identity.userId)) return;
      }
    }
    _setStatus(SellerPushStatus.checking);
    try {
      _capable = await backend.capabilities();
      if (!_current(generation, identity.userId)) return;
      if (!_capable) {
        await _dropActive(identity.userId);
        if (_current(generation, identity.userId)) {
          _setStatus(SellerPushStatus.unavailable);
        }
        return;
      }
      if (!_wanted) {
        _setStatus(SellerPushStatus.available);
        return;
      }
      if (!await platform.permissionGranted()) {
        if (!_current(generation, identity.userId)) return;
        await _dropActive(identity.userId);
        if (_current(generation, identity.userId)) {
          _setStatus(SellerPushStatus.permissionDenied);
        }
        return;
      }
      if (!_current(generation, identity.userId)) return;
      final token = refreshedToken ?? await platform.token().timeout(const Duration(seconds: 10));
      if (!_current(generation, identity.userId)) return;
      if (token == null || token.length < 20 || token.length > 4096) {
        _setStatus(SellerPushStatus.retry);
        return;
      }
      final existing = _registration;
      final recentlyRegistered = _registeredAt != null &&
          DateTime.now().difference(_registeredAt!) < const Duration(minutes: 10);
      if (existing != null && _lastToken == token && recentlyRegistered) {
        _setStatus(SellerPushStatus.active);
        await _openPending();
        return;
      }
      final id = existing?.installationId ??
          (_candidateOwner == identity.userId ? _candidateId : null) ??
          createPushInstallationId();
      _candidateId = id;
      _candidateOwner = identity.userId;
      await backend.register(userId: identity.userId, installationId: id, token: token);
      if (!_current(generation, identity.userId)) return;
      final next = SellerPushRegistration(
        userId: identity.userId,
        installationId: id,
        storeIds: identity.storeIds,
      );
      await store.write(next);
      if (!_current(generation, identity.userId)) {
        await _quiet(store.clear);
        return;
      }
      _registration = next;
      _lastToken = token;
      _registeredAt = DateTime.now();
      _setStatus(SellerPushStatus.active);
      await _openPending();
    } catch (_) {
      if (_current(generation, identity.userId)) {
        _setStatus(SellerPushStatus.retry);
        // A previously registered device remains eligible; a failed first
        // registration has no local authorization marker.
        await _openPending();
      }
    }
  }

  Future<void> _dropActive(String owner) async {
    final ids = <String>{
      if (_registration?.userId == owner) _registration!.installationId,
      if (_candidateOwner == owner && _candidateId != null) _candidateId!,
    };
    _registration = null;
    _candidateId = null;
    _candidateOwner = null;
    _lastToken = null;
    _registeredAt = null;
    _wanted = false;
    await _quiet(store.clear);
    for (final id in ids) {
      await _quiet(() => backend.unregister(userId: owner, installationId: id)
          .timeout(const Duration(seconds: 5)));
    }
    if (ids.isNotEmpty) {
      await _quiet(platform.revokeToken);
      await _quiet(platform.cancelAll);
    }
  }

  Future<void> _foreground(SellerPushMessage message) async {
    final identity = _session, generation = _generation;
    if (identity == null || !_current(generation, identity.userId) ||
        !_wanted || !identity.storeIds.contains(message.storeId) ||
        _registration?.userId != identity.userId ||
        _registration?.permits(message) != true) return;
    try {
      await displayAllowedSellerPush(message: message, store: store, show: platform.show, cancel: platform.cancel);
      if (_current(generation, identity.userId) &&
          _registration?.permits(message) == true) {
        await onForeground?.call(identity.userId, message);
      }
    } catch (_) {}
  }

  Future<void> _tap(SellerPushMessage message) async {
    if (!_sessionKnown || (_session != null && _status == SellerPushStatus.checking)) {
      _pendingTap = message;
      return;
    }
    final identity = _session, generation = _generation;
    if (identity == null || !_current(generation, identity.userId) ||
        !_wanted || !identity.storeIds.contains(message.storeId)) return;
    try {
      final marker = await store.read();
      if (!_current(generation, identity.userId) || marker == null ||
          marker.userId != identity.userId || !marker.permits(message) ||
          !_seenTapEvents.add(message.eventId)) return;
      if (_seenTapEvents.length > 100) _seenTapEvents.remove(_seenTapEvents.first);
      await onOpen?.call(identity.userId, message);
    } catch (_) {}
  }

  Future<void> _openPending() async {
    final message = _pendingTap;
    _pendingTap = null;
    if (message != null) await _tap(message);
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    unawaited(_quiet(platform.dispose));
    super.dispose();
  }
}
