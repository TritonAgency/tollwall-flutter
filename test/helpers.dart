import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tollwall/src/core/config.dart';
import 'package:tollwall/src/core/core.dart';
import 'package:tollwall/src/core/native_store.dart';
import 'package:tollwall/src/core/storage.dart';
import 'package:tollwall/src/events.dart';
import 'package:tollwall/tollwall.dart';

const testKey = 'tw_pk_test_abcdefghijkl';
const paywallId = 'pw_1';

Map<String, Object?> configJson({bool gated = true, bool signedRequired = false, List<String> stores = const ['test'], String? appStoreId, String? playStoreId}) => {
      'project': {'id': 'prj_1', 'name': 'Demo'},
      'environment': 'test',
      'signed_user_ids_required': signedRequired,
      'entitlements': [
        {'identifier': 'pro', 'name': 'Pro'}
      ],
      'products': [
        {
          'identifier': 'pro_monthly',
          'name': 'Pro monthly',
          'type': 'subscription',
          'price': {'amount_cents': 299, 'currency': 'usd', 'interval': 'month', 'interval_count': 1, 'trial_days': 0, 'formatted': r'$2.99', 'formatted_period': r'$2.99 / month'},
          'entitlements': ['pro'],
          'stores': stores,
          'app_store_product_id': appStoreId,
          'play_store_product_id': playStoreId,
        }
      ],
      'offerings': [],
      'paywalls': [
        {'id': paywallId, 'identifier': 'default', 'gated': gated, 'close_button': true, 'url': 'https://pay.tollwall.com/p/$paywallId'}
      ],
      'placements': [
        {
          'name': 'export',
          'rules': [
            {
              'id': 'rule_1',
              'conditions': {},
              'skip_if_entitled': ['pro'],
              'variants': [
                {'id': 'var_a', 'weight': 100, 'paywall_id': paywallId}
              ]
            }
          ]
        }
      ],
    };

Map<String, Object?> customerJson(String id, {bool pro = false, String? expiresAt, String store = 'test'}) => {
      'app_user_id': id,
      'environment': 'test',
      'entitlements': pro
          ? {
              'pro': {'active': true, 'product_identifier': 'pro_monthly', 'store': store, 'period_type': 'normal', 'expires_at': expiresAt, 'will_renew': true}
            }
          : {},
      'active_entitlements': pro ? ['pro'] : [],
      'purchases': [],
      'as_of': '2026-12-14T00:00:00Z',
    };

/// A scripted TollWall API. Records every request.
class FakeApi {
  FakeApi();

  final List<http.Request> requests = [];
  bool offline = false;
  Map<String, Object?> config = configJson();
  final Set<String> entitled = {};
  String etag = '"v1"';
  int eventsStatus = 200;

  /// Overrides: return a response for a path, or null to use the defaults.
  http.Response? Function(http.Request r)? override;

  List<http.Request> to(String method, String pathPrefix) =>
      requests.where((r) => r.method == method && r.url.path.startsWith('/v1/sdk$pathPrefix')).toList();

  Map<String, Object?> body(http.Request r) => (jsonDecode(r.body) as Map).cast<String, Object?>();

  http.Client get client => MockClient((r) async {
        requests.add(r);
        if (offline) throw http.ClientException('offline');
        final o = override?.call(r);
        if (o != null) return o;
        final p = r.url.path.replaceFirst('/v1/sdk', '');
        http.Response json(Object? b, [int status = 200]) => http.Response(jsonEncode(b), status, headers: {'content-type': 'application/json', 'etag': etag});
        if (p == '/config') {
          if (r.headers['If-None-Match'] == etag) return http.Response('', 304, headers: {'etag': etag});
          return json(config);
        }
        if (p.startsWith('/customers/') && p.endsWith('/manage-session')) {
          return json({'url': 'https://pay.tollwall.com/manage/ms_1', 'expires_at': 'x'}, 201);
        }
        if (p.startsWith('/customers/') && p.endsWith('/attributes')) {
          final id = Uri.decodeComponent(p.split('/')[2]);
          return json(customerJson(id, pro: entitled.contains(id)));
        }
        if (p.startsWith('/customers/')) {
          final id = Uri.decodeComponent(p.substring('/customers/'.length));
          return json(customerJson(id, pro: entitled.contains(id)));
        }
        if (p == '/identify') {
          final b = body(r);
          final id = b['app_user_id'] as String;
          if (entitled.contains(b['anonymous_id'])) entitled.add(id);
          return json(customerJson(id, pro: entitled.contains(id)));
        }
        if (p == '/checkout') {
          return json({
            'store': 'test',
            'token': 'tok_1',
            'checkout_id': 'chk_1',
            'product': {'identifier': 'pro_monthly', 'name': 'Pro monthly', 'type': 'subscription', 'price': {'formatted_period': r'$2.99 / month'}, 'entitlements': ['pro']}
          });
        }
        if (p == '/purchases/test') {
          final b = body(r);
          final id = b['app_user_id'] as String;
          if (b['outcome'] == 'success') entitled.add(id);
          return json(customerJson(id, pro: entitled.contains(id)));
        }
        if (p == '/receipts' || p == '/restore') {
          final b = body(r);
          final id = b['app_user_id'] as String;
          if (p == '/receipts') entitled.add(id);
          return json(customerJson(id, pro: entitled.contains(id)));
        }
        if (p == '/events') {
          final n = (body(r)['events'] as List).length;
          return json(eventsStatus == 202 ? {'accepted': 0, 'dropped': n} : {'accepted': n}, eventsStatus);
        }
        return json({'error': {'code': 'not_found', 'message': 'nope'}}, 404);
      });
}

class FakeUi implements PurchaseUi {
  FakeUi({this.simulate = true, this.browserOpens = true});
  bool simulate;
  bool browserOpens;
  final List<ProductDef> sheets = [];
  final List<String> opened = [];
  void Function()? onOpen;

  @override
  Future<bool> confirmTestPurchase(ProductDef product) async {
    sheets.add(product);
    return simulate;
  }

  @override
  Future<bool> openCheckout(String url) async {
    opened.add(url);
    scheduleMicrotask(() => onOpen?.call());
    return browserOpens;
  }
}

class FakeNativeStore implements NativeStore {
  FakeNativeStore(this.store);
  @override
  final String store;
  NativeBuyStatus next = NativeBuyStatus.purchased;
  final List<String> bought = [];
  final List<NativePurchase> finished = [];
  List<NativePurchase> owned = [];
  final StreamController<NativePurchase> ctrl = StreamController<NativePurchase>.broadcast();

  NativePurchase purchaseFor(String id) => store == 'play_store'
      ? NativePurchase(storeProductId: id, purchaseToken: 'play-token-$id')
      : NativePurchase(storeProductId: id, signedTransaction: 'eyJh.eyJi.sig', transactionId: '2000000123');

  @override
  Future<bool> isAvailable() async => true;
  @override
  Future<NativeBuyResult> buy(String storeProductId, {required bool subscription, required String appUserId}) async {
    bought.add(storeProductId);
    return NativeBuyResult(next, purchase: next == NativeBuyStatus.purchased ? purchaseFor(storeProductId) : null);
  }

  @override
  Future<List<NativePurchase>> restorePurchases() async => owned;
  @override
  Future<void> finish(NativePurchase purchase) async => finished.add(purchase);
  @override
  Stream<NativePurchase> get unsolicited => ctrl.stream;
}

class Clock {
  int now = DateTime.utc(2026, 12, 14).millisecondsSinceEpoch;
  int call() => now;
}

Core makeCore(FakeApi api,
    {KeyValueStore? store,
    Clock? clock,
    TollwallOptions options = const TollwallOptions(requestTimeout: Duration(milliseconds: 300)),
    String? appUserId,
    String? signature,
    NativeStore? native,
    String platform = 'android',
    String apiKey = testKey,
    EventHub? eventHub}) {
  var n = 0;
  return Core(
    apiKey: apiKey,
    options: options,
    store: store ?? MemoryStore(),
    httpClient: api.client,
    platform: platform,
    clock: clock?.call,
    device: () => {'platform': platform, 'sdk_version': '0.1.1'},
    newUuid: () => '00000000-0000-4000-8000-00000000000${n++}',
    nativeStore: native,
    requestedUserId: appUserId,
    requestedSignature: signature,
    eventHub: eventHub,
  );
}

/// Lets queued microtasks and zero timers run.
Future<void> settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
