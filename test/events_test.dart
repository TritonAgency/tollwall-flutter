import 'package:flutter_test/flutter_test.dart';
import 'package:tollwall/src/core/config.dart';
import 'package:tollwall/src/core/storage.dart';
import 'package:tollwall/src/events.dart';
import 'package:tollwall/tollwall.dart';

import 'helpers.dart';

void main() {
  group('onEvent', () {
    test('listeners get the event names and flat properties, in order', () async {
      final api = FakeApi();
      final hub = EventHub();
      final core = makeCore(api, eventHub: hub);
      final got = <TollwallAnalyticsEvent>[];
      hub.add(got.add);
      await core.start();
      await settle();
      expect(got, isEmpty, reason: 'the first customer load is not a change');

      final r = await core.register('export', {'count': 2}, () {}, (s) async {
        s.ui = FakeUi();
        await s.onMessage(const BridgeMessage('ready'));
        await s.onMessage(const BridgeMessage('purchase', productIdentifier: 'pro_monthly'));
        return s.done;
      });
      expect(r.outcome, RegisterOutcome.purchased);
      expect(got.map((e) => e.name), [
        'placement_registered',
        'paywall_open',
        'purchase_start',
        'entitlements_changed',
        'purchase_complete',
        'paywall_close',
      ]);
      const paywall = {'placement': 'export', 'paywall_id': paywallId, 'variant_id': 'var_a', 'rule_id': 'rule_1', 'environment': 'test'};
      expect(got[0].properties, paywall);
      expect(got[1].properties, paywall);
      expect(got[2].properties, {...paywall, 'product_identifier': 'pro_monthly'});
      expect(got[3].properties, {'environment': 'test', 'entitlements': 'pro'});
      expect(got[4].properties, {...paywall, 'product_identifier': 'pro_monthly', 'entitlements': 'pro'});
      for (final e in got) {
        expect(e.properties.keys, isNot(contains('app_user_id')));
        expect(e.properties.keys, isNot(contains('params')));
        expect(e.properties.values.every((v) => v is String || v is num || v is bool), isTrue);
      }

      got.clear();
      await core.restore();
      expect(got.single.name, 'restore');
      expect(got.single.properties, {'environment': 'test', 'entitlements': 'pro'});
    });

    test('a decline sends paywall_decline then paywall_close; live keys say live', () async {
      final hub = EventHub();
      final core = makeCore(FakeApi(), eventHub: hub, apiKey: 'tw_pk_live_abcdefghijkl');
      final names = <String>[];
      hub.add((e) {
        names.add(e.name);
        expect(e.properties['environment'], 'live');
      });
      await core.start();
      await core.register('export', {}, () {}, (s) async {
        await s.onMessage(const BridgeMessage('ready'));
        s.dismiss();
        return s.done;
      });
      expect(names, ['placement_registered', 'paywall_open', 'paywall_decline', 'paywall_close']);
    });

    test('a listener that throws is ignored and the others still run', () async {
      final hub = EventHub();
      final core = makeCore(FakeApi(), eventHub: hub);
      final got = <String>[];
      hub.add((_) => throw StateError('boom'));
      hub.add((e) => got.add(e.name));
      await core.start();
      var ran = 0;
      final r = await core.register('nope', {}, () => ran++, null);
      expect((r.outcome, ran), (RegisterOutcome.allowed, 1));
      expect(got, ['placement_registered']);
    });

    test('unsubscribe stops the listener', () async {
      final hub = EventHub();
      final core = makeCore(FakeApi(), eventHub: hub);
      await core.start();
      var a = 0, b = 0;
      final stopA = hub.add((_) => a++);
      hub.add((_) => b++);
      core.track('holdout', null, {'placement': 'export'});
      stopA();
      stopA(); // twice is harmless
      core.track('holdout', null, {'placement': 'export'});
      expect((a, b), (1, 2));
    });

    test('Tollwall.onEvent works before configure and returns a remover', () {
      final stop = Tollwall.onEvent((_) {});
      expect(stop, isA<void Function()>());
      stop();
    });

    test('entitlements_changed fires only when the active set changes', () async {
      final api = FakeApi();
      final hub = EventHub();
      final core = makeCore(api, eventHub: hub);
      final got = <TollwallAnalyticsEvent>[];
      hub.add(got.add);
      await core.start();
      await settle();
      await core.refreshCustomer(force: true);
      expect(got, isEmpty, reason: 'same set as last seen');

      api.entitled.add(core.userId);
      await core.refreshCustomer(force: true);
      await core.refreshCustomer(force: true);
      expect(got.map((e) => (e.name, e.properties['entitlements'])), [('entitlements_changed', 'pro')]);

      api.entitled.remove(core.userId);
      await core.refreshCustomer(force: true);
      expect(got.map((e) => e.properties['entitlements']), ['pro', '']);
    });

    test('a restart with a cached customer does not fire for the cache', () async {
      final api = FakeApi();
      final store = MemoryStore();
      final first = makeCore(api, store: store);
      await first.start();
      await settle();
      api.entitled.add(first.userId);
      await first.refreshCustomer(force: true);

      final hub = EventHub();
      final again = makeCore(api, store: store, eventHub: hub);
      final got = <String>[];
      hub.add((e) => got.add(e.name));
      await again.start();
      await settle();
      await again.refreshCustomer(force: true);
      expect(got, isEmpty);
    });
  });

  group('ClarityAdapter', () {
    test('sets prefixed tags, then sends the prefixed event; values are cut to 255 characters', () {
      final calls = <String>[];
      final adapter = ClarityAdapter(
        sendCustomEvent: (v) => calls.add('event $v'),
        setCustomTag: (k, v) => calls.add('tag $k=$v'),
      );
      adapter(TollwallAnalyticsEvent('purchase_complete', {'placement': 'export', 'product_identifier': 'x' * 300, 'environment': 'test'}));
      expect(calls, [
        'tag tollwall_placement=export',
        'tag tollwall_product_identifier=${'x' * 255}',
        'tag tollwall_environment=test',
        'event tollwall_purchase_complete',
      ]);
    });

    test("takes Clarity's bool-returning functions and plugs into onEvent", () async {
      final calls = <String>[];
      bool sendCustomEvent(String value) {
        calls.add(value);
        return true;
      }

      bool setCustomTag(String key, String value) {
        calls.add('$key=$value');
        return true;
      }

      final hub = EventHub();
      final core = makeCore(FakeApi(), eventHub: hub);
      hub.add(ClarityAdapter(sendCustomEvent: sendCustomEvent, setCustomTag: setCustomTag).call);
      await core.start();
      core.track('holdout', null, {'placement': 'export', 'rule_id': 'rule_1', 'params': {'a': 1}});
      expect(calls, ['tollwall_placement=export', 'tollwall_rule_id=rule_1', 'tollwall_environment=test', 'tollwall_holdout']);
    });
  });
}
