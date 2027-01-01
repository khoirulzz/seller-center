import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'app/app.dart';
import 'data/repositories/seller_repository.dart';
import 'data/services/android_push_platform.dart';
import 'data/services/push_service.dart';
import 'ui/state/seller_push_controller.dart';
import 'ui/state/seller_app_state.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('id_ID');
  final repository = SellerRepository();
  final appState = SellerAppState(repository: repository);
  final push = SellerPushController(
    platform: AndroidSellerPushPlatform(),
    backend: RepositorySellerPushBackend(repository),
    store: PreferencesSellerPushStore(),
  );
  repository.onPushSessionEnding = (userId, bearerToken) => push.endSession(
    ownerId: userId,
    revoke: bearerToken == null ? null :
        (id) => repository.unregisterPushInstallationWithBearer(bearerToken, id),
  );
  // Mulai pemulihan sesi secara asinkron saat aplikasi dibuka
  appState.initializeApp(
    minimumSplashDuration: const Duration(milliseconds: 900),
  );
  runApp(NalaroSellerApp(appState: appState, pushController: push));
}
