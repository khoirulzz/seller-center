import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:go_router/go_router.dart';

import '../core/config/app_config.dart';
import '../core/theme/ns_theme.dart';
import '../data/services/app_update_service.dart';
import '../data/services/push_service.dart';
import '../domain/models/seller_models.dart';
import '../ui/features/updates/app_update_screen.dart';
import '../ui/state/app_update_controller.dart';
import '../ui/state/seller_app_state.dart';
import '../ui/state/seller_push_controller.dart';
import 'router.dart';

class NalaroSellerApp extends StatefulWidget {
  const NalaroSellerApp(
      {super.key, required this.appState, this.updateController, this.pushController});

  final SellerAppState appState;
  final AppUpdateController? updateController;
  final SellerPushController? pushController;

  @override
  State<NalaroSellerApp> createState() => _NalaroSellerAppState();
}

class _NalaroSellerAppState extends State<NalaroSellerApp>
    with WidgetsBindingObserver {
  late final GoRouter _router;
  late final AppUpdateController _updates;

  @override
  void initState() {
    super.initState();
    _router = createSellerRouter(widget.appState, pushController: widget.pushController);
    _updates = widget.updateController ??
        AppUpdateController(service: ShorebirdAppUpdateService());
    WidgetsBinding.instance.addObserver(this);
    final push = widget.pushController;
    if (push != null) {
      push.onOpen = _openPush;
      push.onForeground = _refreshPush;
      widget.appState.addListener(_syncPushSession);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_updates.checkForUpdates());
      if (push != null) {
        unawaited(push.start());
        _syncPushSession();
      }
    });
  }

  void _syncPushSession() {
    final push = widget.pushController, state = widget.appState;
    if (push == null || state.lifecycle == AuthLifecycleState.initializing) return;
    final user = state.user;
    if (state.lifecycle != AuthLifecycleState.authenticatedReady || user?.verified != true) {
      push.setSession(null);
      return;
    }
    final stores = state.stores.where((store) => store.storeRole != StoreRole.unknown)
        .map((store) => store.id).toSet();
    push.setSession(stores.isEmpty ? null : SellerPushSession(user!.id, stores));
  }

  bool _mayOpenPush(String userId, SellerPushMessage message) {
    final state = widget.appState;
    return mounted && state.lifecycle == AuthLifecycleState.authenticatedReady &&
        state.user?.id == userId && state.user?.verified == true &&
        state.stores.any((store) => store.id == message.storeId && store.storeRole != StoreRole.unknown);
  }

  Future<void> _openPush(String userId, SellerPushMessage message) async {
    final state = widget.appState;
    // A tap never discards an unsaved editor or silently opens another tenant
    // without confirming its current authenticated membership.
    if (!_mayOpenPush(userId, message) || state.hasUnsavedFormDraft) return;
    if (state.activeStore?.id != message.storeId) {
      final selected = await state.selectActiveStore(message.storeId);
      if (!selected || !_mayOpenPush(userId, message) ||
          state.activeStore?.id != message.storeId || state.hasUnsavedFormDraft) return;
    }
    if (!_mayOpenPush(userId, message) || state.activeStore?.id != message.storeId) return;
    final target = message.route == 'billing' && !state.activeRole.canChooseBillingPlan
        ? '/notifications'
        : message.location;
    _router.go(target);
  }

  Future<void> _refreshPush(String userId, SellerPushMessage message) async {
    if (_mayOpenPush(userId, message) && widget.appState.activeStore?.id == message.storeId) {
      await widget.appState.refreshNotifications();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_updates.checkForUpdates());
      final push = widget.pushController;
      if (push != null) unawaited(push.refresh());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.appState.removeListener(_syncPushSession);
    widget.pushController?.dispose();
    if (widget.updateController == null) _updates.dispose();
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: NsTheme.light,
      routerConfig: _router,
      builder: (context, child) => AppUpdateScope(
        controller: _updates,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
          child: child,
        ),
      ),
      locale: const Locale('id', 'ID'),
      supportedLocales: const [Locale('id', 'ID'), Locale('en', 'US')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
    );
  }
}
