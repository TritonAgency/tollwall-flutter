import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tollwall/src/core/evaluator.dart';

void main() {
  final fixtures = jsonDecode(File('test/fixtures/placements.json').readAsStringSync()) as Map<String, Object?>;
  final cases = (fixtures['cases'] as List).cast<Map<String, Object?>>();

  test('the shared fixtures are present', () => expect(cases.length, greaterThan(20)));

  for (final c in cases) {
    test(c['name'] as String, () {
      Map<String, Object?> obj(Object? v) => v is Map ? v.cast<String, Object?>() : <String, Object?>{};
      final r = evaluatePlacement(
        placement: c['placement'] is Map ? (c['placement'] as Map).cast<String, Object?>() : null,
        activeEntitlements: ((c['active_entitlements'] as List?) ?? const []).cast<String>(),
        params: obj(c['params']),
        user: obj(c['user']),
        device: obj(c['device']),
        appUserId: c['app_user_id'] as String,
      );
      final e = c['expected'] as Map;
      expect(r.outcome.name, e['outcome']);
      expect(r.ruleId, e['rule_id']);
      expect(r.variantId, e['variant_id']);
      expect(r.paywallId, e['paywall_id']);
      if (e['bucket'] != null && r.ruleId != null) {
        expect(bucketFor(c['app_user_id'] as String, r.ruleId!), e['bucket']);
      }
    });
  }
}
