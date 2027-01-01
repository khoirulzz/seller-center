import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nalaro_seller_center/data/services/seller_api_service.dart';
import 'package:nalaro_seller_center/core/errors/api_exception.dart';
import 'package:nalaro_seller_center/core/errors/ns_error_mapper.dart';

void main() {
  test('push registration uses exact authenticated Android contract without tenant URLs', () async {
    final bodies = <Map<String,dynamic>>[];
    final methods = <String>[];
    final api = SellerApiService(
      baseUrl:'https://example.test',
      httpClient: MockClient((request) async {
        if (request.url.path == '/api/public/capabilities') {
          expect(request.headers['authorization'], isNull);
          return http.Response('{"pushNotifications":true}', 200);
        }
        expect(request.url.path,'/api/push/devices');
        expect(request.headers['authorization'],'Bearer test-jwt');
        methods.add(request.method);
        bodies.add(jsonDecode(request.body) as Map<String,dynamic>);
        return http.Response('{"ok":true}', 200);
      }),
    );
    const installation = '12345678-1234-4123-8123-123456789abc';
    expect(await api.fetchPushCapabilities(), true);
    await api.registerPushInstallation(bearerToken:'test-jwt', installationId:installation, token:'test-token');
    await api.unregisterPushInstallation(bearerToken:'test-jwt', installationId:installation);
    expect(methods,['POST','DELETE']);
    expect(bodies,[{'installationId':installation,'token':'test-token','platform':'android'}, {'installationId':installation}]);
  });

  test('older backend or missing push capability fails closed', () async {
    for (final response in [http.Response('{}',200), http.Response('{"error":"not found"}',404)]) {
      final api = SellerApiService(baseUrl:'https://example.test', httpClient:MockClient((request) async => response));
      expect(await api.fetchPushCapabilities(), false);
    }
  });

  test('network write failure is ambiguous and is never automatically retried', () async {
    var requests = 0;
    final api = SellerApiService(
      baseUrl: 'https://example.test',
      httpClient: MockClient((request) async {
        requests++;
        throw http.ClientException('Connection lost', request.url);
      }),
    );
    await expectLater(
      api.reviewOrderPayment(bearerToken: 'token', storeId: 'shop-a', orderId: 'o1', decision: 'verified', note: ''),
      throwsA(isA<ApiException>()
        .having((e) => e.machineCode, 'machineCode', 'WRITE_RESULT_UNKNOWN')
        .having((e) => NsErrorMapper.toUserMessage(e), 'message', contains('mungkin sudah diproses'))),
    );
    expect(requests, 1);
    await expectLater(
      api.fetchCurrentUser('token'),
      throwsA(isA<ApiException>()
        .having((e) => e.isOffline, 'isOffline', true)
        .having((e) => NsErrorMapper.toUserMessage(e), 'message', contains('Periksa jaringan'))),
    );
    expect(requests, 2);
  });

  test('unreadable successful mutation response is not reported as a certainty', () async {
    final api = SellerApiService(
      baseUrl: 'https://example.test',
      httpClient: MockClient((request) async => http.Response('<unexpected>', 200)),
    );
    await expectLater(
      api.reviewOrderPayment(bearerToken: 'token', storeId: 'shop-a', orderId: 'o1', decision: 'verified', note: ''),
      throwsA(isA<ApiException>()
        .having((e) => e.machineCode, 'machineCode', 'WRITE_RESULT_UNKNOWN')
        .having((e) => NsErrorMapper.toUserMessage(e), 'message', contains('Periksa data terbaru'))),
    );
  });

  test(
    'payment review sends exact backend decision with tenant-scoped path',
    () async {
      late Uri target;
      late Map<String, dynamic> payload;
      final api = SellerApiService(
        baseUrl: 'https://example.test',
        httpClient: MockClient((request) async {
          target = request.url;
          payload = jsonDecode(request.body) as Map<String, dynamic>;
          expect(request.headers['authorization'], 'Bearer token');
          return http.Response(
            '{"ok":true}',
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      await api.reviewOrderPayment(
        bearerToken: 'token',
        storeId: 'store-a',
        orderId: 'order-b',
        decision: 'verified',
        note: 'Dana diterima',
      );
      expect(
        target.path,
        '/api/merchant/stores/store-a/orders/order-b/payment',
      );
      expect(payload['decision'], 'verified');
      expect(payload['note'], 'Dana diterima');
    },
  );
  test('subscription replacement requires explicit consent in the request',
      () async {
    final sent = <Map<String, dynamic>>[];
    final api = SellerApiService(
        baseUrl: 'https://example.test',
        httpClient: MockClient((request) async {
          expect(request.url.path, '/api/merchant/stores/shop-1/billing');
          sent.add(jsonDecode(request.body) as Map<String, dynamic>);
          return http.Response('{"ok":true}', 201);
        }));
    await api.selectSubscriptionPlan(
        bearerToken: 'token', storeId: 'shop-1', planPriceId: 'price-1');
    await api.selectSubscriptionPlan(
        bearerToken: 'token',
        storeId: 'shop-1',
        planPriceId: 'price-2',
        confirmReplace: true);
    expect(sent[0]['confirm_replace'], false);
    expect(sent[1]['confirm_replace'], true);
  });
  test(
    'billing keeps active and pending package identities separate',
    () async {
      final api = SellerApiService(
        baseUrl: 'https://example.test',
        httpClient: MockClient((request) async {
          if (request.url.path == '/api/public/plans')
            return http.Response('{"plans":[]}', 200);
          return http.Response(
            jsonEncode({
              'accessAvailable': true,
              'currentSubscriptionId': 'current-1',
              'entitlements': [
                {
                  'feature_code': 'products',
                  'allowed': true,
                  'limit_value': '0',
                },
              ],
              'pilotUntil': null,
              'subscriptions': [
                {
                  'id': 'pending-2',
                  'name': 'Paket Baru',
                  'status': 'pending',
                  'plan_price_id': 'price-2',
                },
                {
                  'id': 'current-1',
                  'name': 'Paket Aktif',
                  'status': 'active',
                  'plan_price_id': 'price-1',
                },
              ],
              'invoices': <Object?>[],
              'usage': <Object?>[],
              'paymentInstructions': 'Bank Uji',
            }),
            200,
          );
        }),
      );
      final data = await api.fetchBilling(
        bearerToken: 'token',
        storeId: 'shop-1',
      );
      expect(data.accessAvailable, true);
      expect(data.currentSubscriptionId, 'current-1');
      expect(data.entitlements.single.limitValue, 0);
      expect(data.subscriptions.first.status, 'pending');
      expect(data.subscriptions.last.planPriceId, 'price-1');
      expect(data.pilotUntil, isNull);
    },
  );
  test('overview reads tenant ID and correct 30-day summary', () async {
    final api = SellerApiService(
      baseUrl: 'https://example.test',
      httpClient: MockClient((request) async {
        expect(request.url.path, '/api/merchant/stores/shop-1/overview');
        return http.Response(
          '{"summary":{"orders":3,"pending":1,"revenue":"250000"},"lowStock":[]}',
          200,
        );
      }),
    );
    final data = await api.fetchOverview(
      bearerToken: 'token',
      storeId: 'shop-1',
    );
    expect(data.ordersCount, 3);
    expect(data.pendingOrdersCount, 1);
    expect(data.verifiedRevenueIdr, 250000);
  });
}
