import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:tollwall/src/core/config.dart';
import 'package:tollwall/src/core/core.dart';
import 'package:tollwall/src/core/native_store.dart';
import 'package:tollwall/src/core/storage.dart';
import 'package:tollwall/tollwall.dart';

import 'helpers.dart';

/// A presenter that plays the page: ready, then [script] on the session.
PaywallPresenter page(FakeUi ui, Future<void> Function(PaywallSession s) script, {List<PaywallSession>? seen, List<Map<String, Object?>>? states}) =>
    (s) async {
      seen?.add(s);
      s.ui = ui;
      s.sendState = (m) => states?.add(m);
      await s.onMessage(const BridgeMessage('ready'));
      await script(s);
      return s.done;
    };

void main() {
  group('register', () {
    test('fails open with no configuration and no network', () async {
      final api = FakeApi()..offline = true;
      final core = makeCore(api);
      await core.start();
      var ran = 0;
      final r = await core.register('export', {}, () => ran++, (_) async => fail('no paywall without config'));
      expect(ran, 1);
      expect(r.outcome, RegisterOutcome.error);
      expect(r.featureRan, isTrue);
    });

    test('an unknown placement runs the feature', () async {
      final core = makeCore(FakeApi());
      await core.start();
      var ran = 0;
      final r = await core.register('nope', {}, () => ran++, null);
      expect((ran, r.outcome), (1, RegisterOutcome.allowed));
    });

    test('test purchase on the paywall runs the feature and entitles the customer', () async {
      final api = FakeApi();
      final core = makeCore(api);
      await core.start();
      final ui = FakeUi();
      final sessions = <PaywallSession>[];
      final states = <Map<String, Object?>>[];
      final events = <TollwallEvent>[];
      core.events.listen(events.add);
      var ran = 0;
      final r = await core.register('export', {'count': 2}, () => ran++, page(ui, (s) => s.onMessage(const BridgeMessage('purchase', productIdentifier: 'pro_monthly')), seen: sessions, states: states));
      expect(r.outcome, RegisterOutcome.purchased);
      expect(ran, 1);
      expect(ui.sheets.single.name, 'Pro monthly');
      expect(core.activeEntitlements(), {'pro'});
      final url = Uri.parse(sessions.single.url);
      expect(url.queryParameters['pk'], testKey);
      expect(url.queryParameters['embed'], 'webview');
      expect(url.queryParameters['placement'], 'export');
      expect(url.queryParameters['user'], startsWith(anonymousPrefix));
      expect(states.first, {'type': 'state', 'purchasing': true});
      final checkout = api.body(api.to('POST', '/checkout').single);
      expect(checkout['paywall_id'], paywallId);
      expect(checkout['variant_id'], 'var_a');
      expect(api.body(api.to('POST', '/purchases/test').single)['outcome'], 'success');
      await settle();
      expect(events.whereType<PaywallPresented>(), hasLength(1));
      expect(events.whereType<PurchaseCompleted>(), hasLength(1));
      expect(events.whereType<PaywallDismissed>().single.result, PaywallResult.purchased);

      // Entitled now: the rule is skipped.
      final again = await core.register('export', {}, () => ran++, (_) async => fail('entitled'));
      expect((again.outcome, ran), (RegisterOutcome.allowed, 2));

      await core.flush();
      final names = api.to('POST', '/events').expand((r) => (api.body(r)['events'] as List).map((e) => (e as Map)['name'])).toList();
      expect(names, containsAll(['placement_registered', 'paywall_open', 'purchase_start', 'purchase_complete', 'paywall_close']));
      expect(api.to('GET', '/config').single.headers['X-Tollwall-Platform'], 'android');
    });

    test('canceling the test sheet keeps the paywall open and spends the token', () async {
      final api = FakeApi();
      final core = makeCore(api);
      await core.start();
      final ui = FakeUi(simulate: false);
      final states = <Map<String, Object?>>[];
      var ran = 0;
      final r = await core.register('export', {}, () => ran++, page(ui, (s) async {
        await s.onMessage(const BridgeMessage('purchase', productIdentifier: 'pro_monthly'));
        s.dismiss();
      }, states: states));
      expect(r.outcome, RegisterOutcome.declined);
      expect(ran, 0, reason: 'gated paywall');
      expect(states.last, {'type': 'state', 'purchasing': false});
      await settle();
      expect(api.body(api.to('POST', '/purchases/test').single)['outcome'], 'cancel');
    });

    test('closing a paywall that is not gated runs the feature', () async {
      final api = FakeApi()..config = configJson(gated: false);
      final core = makeCore(api);
      await core.start();
      var ran = 0;
      final r = await core.register('export', {}, () => ran++, page(FakeUi(), (s) => s.onMessage(const BridgeMessage('close'))));
      expect((r.outcome, ran, r.featureRan), (RegisterOutcome.declined, 1, true));
    });

    test('a paywall that cannot be shown keeps a gated feature closed', () async {
      final core = makeCore(FakeApi());
      await core.start();
      var ran = 0;
      final r = await core.register('export', {}, () => ran++, (_) async => null);
      expect((r.outcome, ran), (RegisterOutcome.error, 0));
    });

    test('restore on the paywall that finds nothing says so', () async {
      final core = makeCore(FakeApi());
      await core.start();
      final states = <Map<String, Object?>>[];
      await core.register('export', {}, () {}, page(FakeUi(), (s) async {
        await s.onMessage(const BridgeMessage('restore'));
        s.dismiss();
      }, states: states));
      expect(states.last['error'], PaywallSession.errorText(SessionError.restoreNone));
    });
  });

  group('web checkout', () {
    test('return deep link, then polling until the entitlement shows', () async {
      final api = FakeApi();
      api.override = (r) => r.url.path.endsWith('/checkout')
          ? http.Response(jsonEncode({'store': 'stripe', 'url': 'https://checkout.stripe.com/c/1', 'checkout_id': 'chk'}), 200)
          : null;
      final core = makeCore(api, options: const TollwallOptions(returnUrl: 'myapp://tollwall', requestTimeout: Duration(milliseconds: 300)));
      await core.start();
      final ui = FakeUi();
      ui.onOpen = () {
        api.entitled.add(core.userId);
        expect(core.handleReturnUrl('myapp://tollwall?tollwall=success'), isTrue);
      };
      final r = await core.purchase('pro_monthly', ui);
      expect(r.status, PurchaseStatus.purchased);
      expect(ui.opened.single, 'https://checkout.stripe.com/c/1');
      expect(api.body(api.to('POST', '/checkout').single)['return_url'], 'myapp://tollwall');
    });

    test('canceled return ends as canceled', () async {
      final api = FakeApi();
      api.override = (r) => r.url.path.endsWith('/checkout') ? http.Response(jsonEncode({'store': 'stripe', 'url': 'https://checkout.stripe.com/c/1'}), 200) : null;
      final core = makeCore(api, options: const TollwallOptions(returnUrl: 'myapp://tollwall'));
      await core.start();
      final ui = FakeUi()..onOpen = () => core.handleReturnUrl('myapp://tollwall?tollwall=canceled');
      expect((await core.purchase('pro_monthly', ui)).status, PurchaseStatus.canceled);
    });

    test('return URL matching', () {
      expect(PaywallUrls.returnOutcome('myapp://tollwall?tollwall=success', 'myapp://tollwall'), 'success');
      expect(PaywallUrls.returnOutcome('myapp://tollwall', 'myapp://tollwall'), '');
      expect(PaywallUrls.returnOutcome('myapp://tollwallx?tollwall=success', 'myapp://tollwall'), isNull);
      expect(PaywallUrls.returnOutcome('other://x', 'myapp://tollwall'), isNull);
      expect(PaywallUrls.isOnHost('https://pay.tollwall.com/p/x', 'pay.tollwall.com'), isTrue);
      expect(PaywallUrls.isOnHost('https://pay.tollwall.com.evil.com/p', 'pay.tollwall.com'), isFalse);
      expect(PaywallUrls.isOnHost('http://pay.tollwall.com/p', 'pay.tollwall.com'), isFalse);
    });
  });

  group('caching and offline', () {
    test('config revalidates with the ETag; caches survive a restart offline', () async {
      final api = FakeApi();
      final store = MemoryStore();
      final clock = Clock();
      final core = makeCore(api, store: store, clock: clock);
      await core.start();
      await core.purchase('pro_monthly', FakeUi());
      expect(core.activeEntitlements(), {'pro'});
      final userId = core.userId;

      clock.now += const Duration(minutes: 10).inMilliseconds;
      await core.refreshConfig(force: false);
      expect(api.to('GET', '/config').last.headers['If-None-Match'], '"v1"');

      // Relaunch offline: same customer, still entitled, and the gate does not ask.
      api.offline = true;
      final again = makeCore(api, store: store, clock: clock);
      await again.start();
      expect(again.userId, userId);
      expect(again.activeEntitlements(), {'pro'});
      var ran = 0;
      await again.register('export', {}, () => ran++, (_) async => fail('entitled offline'));
      expect(ran, 1);
      expect((await again.customerInfo()).activeEntitlements, ['pro']);
    });

    test('an expired entitlement stays active only for the offline grace', () async {
      final api = FakeApi();
      final clock = Clock();
      final exp = DateTime.fromMillisecondsSinceEpoch(clock.now, isUtc: true).add(const Duration(hours: 1)).toIso8601String();
      api.override = (r) => r.url.path.contains('/customers/')
          ? http.Response(jsonEncode(customerJson(Uri.decodeComponent(r.url.pathSegments.last), pro: true, expiresAt: exp)), 200)
          : null;
      final core = makeCore(api, clock: clock);
      await core.start();
      await core.customerInfo(forceRefresh: true);
      clock.now += const Duration(days: 2).inMilliseconds;
      expect(core.activeEntitlements(), {'pro'});
      clock.now += const Duration(days: 2).inMilliseconds;
      expect(core.activeEntitlements(), isEmpty);
    });

    test('customerInfo throws network with no cache and no network', () async {
      final core = makeCore(FakeApi()..offline = true);
      await core.start();
      await expectLater(core.customerInfo(), throwsA(isA<TollwallException>().having((e) => e.code, 'code', 'network')));
    });
  });

  group('identity and signatures', () {
    test('identify aliases the anonymous customer and carries purchases', () async {
      final api = FakeApi();
      final core = makeCore(api);
      await core.start();
      await core.purchase('pro_monthly', FakeUi());
      final anon = core.userId;
      await core.identify('user_42', attributes: {'plan': 'team'}, userSignature: 'sig42');
      final id = api.to('POST', '/identify').last;
      expect(api.body(id)['anonymous_id'], anon);
      expect(api.body(id)['attributes'], {'plan': 'team'});
      expect(id.headers['X-Tollwall-User-Signature'], 'sig42');
      expect(core.userId, 'user_42');
      expect(core.activeEntitlements(), {'pro'});
      await core.reset();
      expect(core.userId, startsWith(anonymousPrefix));
      expect(core.userId, isNot(anon));
    });

    test('invalid ids are refused', () {
      for (final bad in ['', 'null', 'Guest', ' x', 'a/b', '0', 'x' * 101]) {
        expect(isValidUserId(bad), isFalse, reason: bad);
      }
      expect(isValidUserId('user_42'), isTrue);
    });

    test('required signatures: no request without one, the provider is asked once', () async {
      final api = FakeApi()..config = configJson(signedRequired: true);
      final store = MemoryStore();
      final core = makeCore(api, store: store, appUserId: 'user_7');
      await core.start();
      await core.refreshConfig(force: true);
      await core.refreshCustomer(force: true);
      expect(api.to('GET', '/customers/user_7').where((r) => r.headers['X-Tollwall-User-Signature'] != null), isEmpty);

      var asked = 0;
      final signed = makeCore(api,
          store: store,
          appUserId: 'user_7',
          options: TollwallOptions(userSignatureProvider: (id) async {
            asked++;
            return 'sig-$id';
          }));
      await signed.start();
      await signed.refreshCustomer(force: true);
      await signed.refreshCustomer(force: true);
      expect(asked, 1);
      expect(api.to('GET', '/customers/user_7').last.headers['X-Tollwall-User-Signature'], 'sig-user_7');
    });

    test('a refused signature surfaces as TollwallUserSignatureException and keeps the cache', () async {
      final api = FakeApi();
      final core = makeCore(api, appUserId: 'user_9', signature: 'bad');
      await core.start();
      await core.purchase('pro_monthly', FakeUi());
      api.override = (r) => http.Response(jsonEncode({'error': {'code': 'invalid_user_signature', 'message': 'no'}}), 401);
      await expectLater(core.restore(), throwsA(isA<TollwallUserSignatureException>()));
      expect(core.activeEntitlements(), {'pro'});
    });
  });

  group('store purchases', () {
    test('Google Play: buys natively and sends the purchase token', () async {
      final api = FakeApi()..config = configJson(stores: ['test', 'play_store']);
      final play = FakeNativeStore('play_store');
      final core = makeCore(api, native: play, options: const TollwallOptions(storeProductIds: {'pro_monthly': 'pro.monthly'}));
      await core.start();
      await core.refreshConfig(force: true);
      final r = await core.purchase('pro_monthly', FakeUi());
      expect(r.status, PurchaseStatus.purchased);
      expect(play.bought, ['pro.monthly']);
      expect(play.finished, hasLength(1));
      expect(api.to('POST', '/checkout'), isEmpty);
      final b = api.body(api.to('POST', '/receipts').single);
      expect(b, {'app_user_id': core.userId, 'store': 'play_store', 'product_identifier': 'pro_monthly', 'purchase_token': 'play-token-pro.monthly'});
    });

    test('Google Play: buys the play_store_product_id from the config; an explicit storeProductIds entry still wins', () async {
      final api = FakeApi()..config = configJson(stores: ['play_store'], playStoreId: 'com.demo.pro.monthly');
      final play = FakeNativeStore('play_store');
      final core = makeCore(api, native: play);
      await core.start();
      await core.refreshConfig(force: true);
      expect((await core.purchase('pro_monthly', FakeUi())).status, PurchaseStatus.purchased);
      expect(play.bought, ['com.demo.pro.monthly']);

      final api2 = FakeApi()..config = configJson(stores: ['play_store'], playStoreId: 'com.demo.pro.monthly');
      final play2 = FakeNativeStore('play_store');
      final core2 = makeCore(api2, native: play2, options: const TollwallOptions(storeProductIds: {'pro_monthly': 'override.id'}));
      await core2.start();
      await core2.refreshConfig(force: true);
      await core2.purchase('pro_monthly', FakeUi());
      expect(play2.bought, ['override.id']);

      // Purchases that arrive on their own are matched by the config's Play id.
      play.ctrl.add(const NativePurchase(storeProductId: 'com.demo.pro.monthly', purchaseToken: 'tok-y'));
      await settle();
      expect(api.body(api.to('POST', '/receipts').last)['product_identifier'], 'pro_monthly');
    });

    test('a purchase started from a paywall sends its attribution on the receipt; restores do not', () async {
      final api = FakeApi()..config = configJson(stores: ['play_store'], playStoreId: 'com.demo.pro.monthly');
      final play = FakeNativeStore('play_store');
      final core = makeCore(api, native: play);
      await core.start();
      await core.refreshConfig(force: true);
      const via = PaywallInfo(placement: 'export', paywallId: paywallId, ruleId: 'rule_1', variantId: 'var_a', gated: true);
      expect((await core.purchase('pro_monthly', FakeUi(), via: via)).status, PurchaseStatus.purchased);
      final b = api.body(api.to('POST', '/receipts').single);
      expect(b, {'app_user_id': core.userId, 'store': 'play_store', 'product_identifier': 'pro_monthly', 'purchase_token': 'play-token-com.demo.pro.monthly', 'paywall_id': paywallId, 'placement': 'export', 'variant_id': 'var_a'});

      play.owned = [const NativePurchase(storeProductId: 'com.demo.pro.monthly', purchaseToken: 'tok-old', restored: true)];
      await core.restore(via: via);
      final restored = api.body(api.to('POST', '/receipts').last);
      expect(restored['purchase_token'], 'tok-old');
      expect(restored.keys, isNot(contains('paywall_id')));
    });

    test('App Store: a paywall purchase carries attribution without a variant when there is none', () async {
      final api = FakeApi()..config = configJson(stores: ['app_store'], appStoreId: 'com.demo.pro.monthly');
      final core = makeCore(api, native: FakeNativeStore('app_store'), platform: 'ios');
      await core.start();
      await core.refreshConfig(force: true);
      await core.purchase('pro_monthly', FakeUi(), via: const PaywallInfo(placement: 'export', paywallId: paywallId, gated: true));
      final b = api.body(api.to('POST', '/receipts').single);
      expect((b['paywall_id'], b['placement'], b.containsKey('variant_id')), (paywallId, 'export', false));
    });

    test('App Store: sends the StoreKit 2 JWS; products without a store id use the web checkout', () async {
      final api = FakeApi()..config = configJson(stores: ['test', 'app_store'], appStoreId: 'com.demo.pro.monthly');
      final apple = FakeNativeStore('app_store');
      final core = makeCore(api, native: apple, platform: 'ios');
      await core.start();
      await core.refreshConfig(force: true);
      expect((await core.purchase('pro_monthly', FakeUi())).status, PurchaseStatus.purchased);
      final b = api.body(api.to('POST', '/receipts').single);
      expect(b['store'], 'app_store');
      expect(b['signed_transaction'], 'eyJh.eyJi.sig');
      expect(b.containsKey('transaction_id'), isFalse);

      final noStore = FakeApi()..config = configJson(stores: ['test']);
      final core2 = makeCore(noStore, native: FakeNativeStore('app_store'), platform: 'ios');
      await core2.start();
      await core2.refreshConfig(force: true);
      expect((await core2.purchase('pro_monthly', FakeUi())).status, PurchaseStatus.purchased);
      expect(noStore.to('POST', '/receipts'), isEmpty);
      expect(noStore.to('POST', '/checkout'), hasLength(1));
    });

    test('store cancel and pending', () async {
      final api = FakeApi()..config = configJson(stores: ['play_store']);
      final play = FakeNativeStore('play_store')..next = NativeBuyStatus.canceled;
      final core = makeCore(api, native: play);
      await core.start();
      await core.refreshConfig(force: true);
      expect((await core.purchase('pro_monthly', FakeUi())).status, PurchaseStatus.canceled);
      play.next = NativeBuyStatus.pending;
      final r = await core.purchase('pro_monthly', FakeUi());
      expect((r.status, r.error?.code), (PurchaseStatus.pending, 'purchase_pending'));
      expect(api.to('POST', '/receipts'), isEmpty);
    });

    test('restore submits current store purchases first, then /restore', () async {
      final api = FakeApi()..config = configJson(stores: ['play_store']);
      final play = FakeNativeStore('play_store')..owned = [const NativePurchase(storeProductId: 'pro_monthly', purchaseToken: 'tok-old', restored: true)];
      final core = makeCore(api, native: play);
      await core.start();
      await core.refreshConfig(force: true);
      final info = await core.restore();
      expect(info.activeEntitlements, ['pro']);
      final paths = api.requests.where((r) => r.method == 'POST').map((r) => r.url.path).where((p) => p.endsWith('/receipts') || p.endsWith('/restore')).toList();
      expect(paths, ['/v1/sdk/receipts', '/v1/sdk/restore']);
      expect(api.body(api.to('POST', '/receipts').single)['purchase_token'], 'tok-old');
    });

    test('purchases made outside the app are submitted when they arrive', () async {
      final api = FakeApi()..config = configJson(stores: ['play_store']);
      final play = FakeNativeStore('play_store');
      final core = makeCore(api, native: play);
      await core.start();
      await core.refreshConfig(force: true);
      play.ctrl.add(const NativePurchase(storeProductId: 'pro_monthly', purchaseToken: 'tok-x'));
      await settle();
      expect(api.to('POST', '/receipts'), hasLength(1));
      expect(play.finished, hasLength(1));
      expect(core.activeEntitlements(), {'pro'});
    });
  });

  group('events', () {
    test('a 202 with dropped events is final; oversized params are left out', () async {
      final api = FakeApi()..eventsStatus = 202;
      final core = makeCore(api);
      await core.start();
      core.track('restore', null, {'params': {'big': 'x' * 2000}});
      await settle();
      await core.flush();
      expect(core.pendingEventCount, 0);
      final sent = (api.body(api.to('POST', '/events').single)['events'] as List).single as Map;
      expect(sent.containsKey('params'), isFalse);
      await core.flush();
      expect(api.to('POST', '/events'), hasLength(1));
    });

    test('offline events stay queued for later', () async {
      final api = FakeApi();
      final core = makeCore(api);
      await core.start();
      api.offline = true;
      core.track('restore', null, null);
      await settle();
      await core.flush();
      expect(core.pendingEventCount, 1);
      api.offline = false;
      await core.flush();
      expect(core.pendingEventCount, 0);
    });
  });

  test('manage link', () async {
    final core = makeCore(FakeApi());
    await core.start();
    expect(await core.manageSubscriptionsUrl(), 'https://pay.tollwall.com/manage/ms_1');
  });

  test('CustomerInfo parsing', () {
    final info = CustomerInfo.fromJson(customerJson('u', pro: true, expiresAt: '2026-12-31T00:00:00Z'))!;
    expect(info.isActive('pro'), isTrue);
    expect(info.entitlements['pro']!.expiresAt, DateTime.utc(2026, 12, 31));
    expect(CustomerInfo.fromJson('nope'), isNull);
  });
}
