import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nalaro_seller_center/core/errors/api_exception.dart';
import 'package:nalaro_seller_center/data/repositories/seller_repository.dart';
import 'package:nalaro_seller_center/data/services/firebase_auth_service.dart';
import 'package:nalaro_seller_center/data/services/local_draft_service.dart';
import 'package:nalaro_seller_center/data/services/seller_api_service.dart';
import 'package:nalaro_seller_center/domain/models/seller_models.dart';
import 'package:nalaro_seller_center/ui/state/seller_app_state.dart';

FirebaseSession session({bool expired = false}) => FirebaseSession(
    uid: 'firebase-admin',
    email: 'admin@example.test',
    idToken: 'id-token',
    refreshToken: 'refresh',
    emailVerified: true,
    expiresAt: DateTime.now().add(Duration(hours: expired ? -1 : 1)));
const admin = UserIdentity(
    id: 'internal-admin',
    email: 'admin@example.test',
    verified: true,
    admin: true);

class MemoryDrafts extends LocalDraftService {
  Map<String, dynamic>? saved;
  @override
  Future<void> saveSessionJson(Map<String, dynamic> value) async {
    saved = value;
  }

  @override
  Future<Map<String, dynamic>?> loadSessionJson() async => saved;
  @override
  Future<void> clearSession() async {
    saved = null;
  }

  @override
  Future<String?> loadActiveStoreId(String userId) async => null;
}

class FakeAuth extends FirebaseAuthService {
  Completer<FirebaseSession>? login, refresh;
  FirebaseSession value = session();
  @override
  Future<FirebaseSession> signInWithPassword(
          {required String email, required String password}) async =>
      login == null ? value : login!.future;
  @override
  Future<FirebaseSession> refreshSession(FirebaseSession current) async =>
      refresh == null ? session() : refresh!.future;
}
class RejectingAuth extends FakeAuth {
  @override
  Future<FirebaseSession> signInWithPassword({required String email,required String password}) async => throw const ApiException(message:'Login ditolak.',statusCode:401);
}

class FakeAPI extends SellerApiService {
  UserIdentity identity = admin;
  final notifications = <String, Completer<Map<String, dynamic>>>{};
  @override
  Future<UserIdentity?> fetchCurrentUser(String token) async => identity;
  @override
  Future<List<MerchantStore>> fetchStores(String token) async => [];
  @override
  Future<Map<String, dynamic>> workspaceResource(
          {required String bearerToken,
          required String storeId,
          required String resource,
          String method = 'GET',
          Object? body,
          Map<String, String>? query}) async =>
      notifications[storeId]!.future;
}

void main() {
  test('push cleanup receives original authenticated identity and JWT before logout', () async {
    final repo = SellerRepository(authService: FakeAuth(), apiService: FakeAPI(), draftService:MemoryDrafts());
    await repo.signIn(email:admin.email, password:'test');
    final cleanup = Completer<void>();
    final started = Completer<void>();
    repo.onPushSessionEnding = (userId,bearer) async {
      expect(userId,admin.id);
      expect(bearer,'id-token');
      expect(repo.currentSession?.idToken,'id-token');
      started.complete();
      await cleanup.future;
    };
    final pending = repo.signOut();
    await started.future;
    expect(repo.currentSession,isNull);
    expect(repo.currentUser,isNull);
    cleanup.complete();
    await pending;
  });

  test('verification send failure retains the new account and allows resend', () async {
    final drafts = MemoryDrafts();
    var signups = 0, verifications = 0;
    final auth = FirebaseAuthService(httpClient: MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (request.url.path.endsWith('accounts:signUp')) {
        signups++;
        return http.Response(jsonEncode({
          'localId': 'new-user', 'idToken': 'fake-id', 'refreshToken': 'fake-refresh',
          'email': 'seller@example.test', 'expiresIn': '3600',
        }), 200);
      }
      expect(request.url.path, endsWith('accounts:sendOobCode'));
      expect(drafts.saved?['uid'], 'new-user');
      expect(body['idToken'], 'fake-id');
      expect(body['requestType'], 'VERIFY_EMAIL');
      expect(body['continueUrl'], 'https://nalaro.store/verify');
      verifications++;
      return verifications == 1
          ? http.Response('{"error":{"message":"SERVICE_UNAVAILABLE"}}', 503)
          : http.Response('{}', 200);
    }));
    final repo = SellerRepository(authService: auth, apiService: FakeAPI(), draftService: drafts);
    final state = SellerAppState(repository: repo);
    expect(await state.register('seller@example.test', 'Password123'), true);
    expect(state.lifecycle, AuthLifecycleState.unverifiedEmail);
    expect(state.user?.email, 'seller@example.test');
    expect(state.user?.verified, false);
    expect(drafts.saved?['uid'], 'new-user');
    await repo.resendVerificationEmail();
    expect(signups, 1);
    expect(verifications, 2);
    state.dispose();
  });

  test('failed account creation never attempts verification or persists a session', () async {
    final drafts = MemoryDrafts();
    var calls = 0;
    final auth = FirebaseAuthService(httpClient: MockClient((request) async {
      calls++;
      expect(request.url.path, endsWith('accounts:signUp'));
      return http.Response('{"error":{"message":"EMAIL_EXISTS"}}', 400);
    }));
    final repo = SellerRepository(authService: auth, apiService: FakeAPI(), draftService: drafts);
    await expectLater(repo.register(email:'seller@example.test', password:'Password123'), throwsA(isA<ApiException>()));
    expect(calls, 1);
    expect(drafts.saved, isNull);
  });

  test('incomplete successful signup response cannot persist an invalid session', () async {
    final drafts = MemoryDrafts();
    final auth = FirebaseAuthService(httpClient: MockClient((request) async {
      expect(request.url.path, endsWith('accounts:signUp'));
      return http.Response('{}', 200);
    }));
    final repo = SellerRepository(authService: auth, apiService: FakeAPI(), draftService: drafts);
    await expectLater(repo.register(email:'seller@example.test', password:'Password123'),
      throwsA(isA<ApiException>().having((error) => error.message, 'message', contains('belum dapat dipastikan'))));
    expect(repo.currentUser, isNull);
    expect(drafts.saved, isNull);
  });

  test('late verification response cannot restore a signed-out new account', () async {
    final drafts = MemoryDrafts(), sending = Completer<void>();
    final delivery = Completer<http.Response>();
    final auth = FirebaseAuthService(httpClient: MockClient((request) async {
      if (request.url.path.endsWith('accounts:signUp')) {
        return http.Response(jsonEncode({
          'localId': 'new-user', 'idToken': 'fake-id', 'refreshToken': 'fake-refresh',
          'email': 'seller@example.test', 'expiresIn': '3600',
        }), 200);
      }
      expect(drafts.saved?['uid'], 'new-user');
      sending.complete();
      return delivery.future;
    }));
    final repo = SellerRepository(authService: auth, apiService: FakeAPI(), draftService: drafts);
    final pending = repo.register(email:'seller@example.test', password:'Password123');
    final rejected = expectLater(pending, throwsA(isA<ApiException>()));
    await sending.future;
    await repo.signOut();
    delivery.complete(http.Response('{}', 200));
    await rejected;
    expect(repo.currentSession, isNull);
    expect(drafts.saved, isNull);
  });

  test('password reset uses canonical continue URL and does not reveal account existence', () async {
    final auth = FirebaseAuthService(httpClient: MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(request.url.path, endsWith('accounts:sendOobCode'));
      expect(body['requestType'], 'PASSWORD_RESET');
      expect(body['email'], 'unknown@example.test');
      expect(body['continueUrl'], 'https://nalaro.store/login');
      return http.Response('{"error":{"message":"EMAIL_NOT_FOUND"}}', 400);
    }));
    await auth.sendPasswordResetEmail(' unknown@example.test ');
  });


  test('failed login removes an older persisted session',() async {
    final drafts=MemoryDrafts()..saved=session().toJson();
    final repo=SellerRepository(authService:RejectingAuth(),apiService:FakeAPI(),draftService:drafts);
    await expectLater(repo.signIn(email:admin.email,password:'wrong'),throwsA(isA<ApiException>()));
    expect(drafts.saved,isNull);expect(repo.currentUser,isNull);
  });
  test('a late login cannot restore a signed-out session', () async {
    final auth = FakeAuth()..login = Completer<FirebaseSession>(),
        drafts = MemoryDrafts();
    final repo = SellerRepository(
        authService: auth, apiService: FakeAPI(), draftService: drafts);
    final pending = repo.signIn(email: admin.email, password: 'test');
    final rejected = expectLater(pending, throwsA(isA<ApiException>()));
    await repo.signOut();
    auth.login!.complete(session());
    await rejected;
    expect(repo.currentUser, isNull);
    expect(repo.currentSession, isNull);
    expect(drafts.saved, isNull);
  });
  test('an expired-token refresh cannot overwrite logout', () async {
    final auth = FakeAuth()
          ..value = session(expired: true)
          ..refresh = Completer<FirebaseSession>(),
        drafts = MemoryDrafts();
    final repo = SellerRepository(
        authService: auth, apiService: FakeAPI(), draftService: drafts);
    await repo.signIn(email: admin.email, password: 'test');
    final pending = repo.fetchStores(),
        rejected = expectLater(pending, throwsA(isA<ApiException>()));
    await repo.signOut();
    auth.refresh!.complete(session());
    await rejected;
    expect(repo.currentUser, isNull);
    expect(drafts.saved, isNull);
  });
  test('backend identity must match the authenticated Firebase email',
      () async {
    final api = FakeAPI()
      ..identity = const UserIdentity(
          id: 'other',
          email: 'seller@example.test',
          verified: true,
          admin: false);
    final repo = SellerRepository(
        authService: FakeAuth(), apiService: api, draftService: MemoryDrafts());
    await expectLater(repo.signIn(email: admin.email, password: 'test'),
        throwsA(isA<ApiException>()));
    expect(repo.currentUser, isNull);
  });
  test('admin without merchant membership enters a separate lifecycle',
      () async {
    final repo = SellerRepository(
        authService: FakeAuth(),
        apiService: FakeAPI(),
        draftService: MemoryDrafts());
    final state = SellerAppState(repository: repo);
    expect(await state.signIn(admin.email, 'test'), isTrue);
    expect(state.lifecycle, AuthLifecycleState.platformAdmin);
    expect(state.activeStore, isNull);
    expect(state.stores, isEmpty);
    state.dispose();
  });
  test('old store notifications never replace the active store cache',
      () async {
    final api = FakeAPI();
    final repo = SellerRepository(
        authService: FakeAuth(), apiService: api, draftService: MemoryDrafts());
    await repo.signIn(email: admin.email, password: 'test');
    api.notifications['a'] = Completer();
    api.notifications['b'] = Completer();
    final a = repo.fetchNotifications('a');
    await Future<void>.delayed(Duration.zero);
    repo.clearNotifications();
    final b = repo.fetchNotifications('b');
    api.notifications['b']!.complete({
      'notifications': [
        {'key': 'b-notification', 'title': 'B', 'route': 'chat'}
      ]
    });
    await b;
    api.notifications['a']!.complete({
      'notifications': [
        {'key': 'a-notification', 'title': 'A', 'route': 'orders'}
      ]
    });
    await a;
    expect(repo.getNotificationsForUser().single.storeId, 'b');
  });
}
