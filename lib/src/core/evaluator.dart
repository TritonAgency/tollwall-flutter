// Placement evaluation (spec section 4). Identical in every TollWall SDK and pinned by the shared
// fixtures in test/fixtures/placements.json. Pure Dart.
import 'dart:convert';

import 'package:crypto/crypto.dart';

enum Outcome { allow, holdout, paywall }

class Evaluation {
  const Evaluation(this.outcome, {this.ruleId, this.variantId, this.paywallId});

  static const allow = Evaluation(Outcome.allow);

  final Outcome outcome;
  final String? ruleId;
  final String? variantId;
  final String? paywallId;
}

/// Sentinel for a missing attribute (absent, null, or reached through a non-object).
const Object _missing = _Missing();

class _Missing {
  const _Missing();
}

Object? resolveAttr(Map<String, Object?> scope, String path) {
  Object? cur = scope;
  for (final seg in path.split('.')) {
    if (cur is! Map) return _missing;
    if (!cur.containsKey(seg)) return _missing;
    cur = cur[seg];
  }
  return cur ?? _missing;
}

bool _isPrimitive(Object? v) => v is String || v is num || v is bool;

/// Strict: same JSON type and same value. "2" never equals 2; 2 equals 2.0.
bool strictEq(Object? a, Object? b) {
  if (!_isPrimitive(a) || !_isPrimitive(b)) return false;
  if (a is num && b is num) return a == b;
  if (a is String && b is String) return a == b;
  if (a is bool && b is bool) return a == b;
  return false;
}

/// Numbers numerically, strings by UTF-16 code unit. Null for any other combination.
int? _compare(Object? a, Object? b) {
  if (a is num && b is num) return a < b ? -1 : (a > b ? 1 : 0);
  if (a is String && b is String) return a.compareTo(b).sign;
  return null;
}

bool matchCondition(Object? cond, Map<String, Object?> scope) {
  if (cond is! Map) return false;
  final attr = cond['attr'];
  if (attr is! String) return false;
  final actual = resolveAttr(scope, attr);
  final missing = identical(actual, _missing);
  final value = cond['value'];
  switch (cond['op']) {
    case 'exists':
      return value == false ? missing : !missing;
    case 'neq':
      return missing || !strictEq(actual, value);
    case 'eq':
      return !missing && strictEq(actual, value);
    case 'gt':
    case 'gte':
    case 'lt':
    case 'lte':
      if (missing) return false;
      final c = _compare(actual, value);
      if (c == null) return false;
      switch (cond['op']) {
        case 'gt':
          return c > 0;
        case 'gte':
          return c >= 0;
        case 'lt':
          return c < 0;
        default:
          return c <= 0;
      }
    case 'in':
      return !missing && value is List && value.any((v) => strictEq(actual, v));
    case 'contains':
      if (actual is String) return value is String && actual.contains(value);
      if (actual is List) return actual.any((v) => strictEq(v, value));
      return false;
    default:
      return false; // an unknown operator never matches
  }
}

bool matchConditions(Object? conditions, Map<String, Object?> scope) {
  if (conditions is! Map) return true;
  final all = conditions['all'];
  final any = conditions['any'];
  if (all is List && !all.every((c) => matchCondition(c, scope))) return false;
  if (any is List && any.isNotEmpty && !any.any((c) => matchCondition(c, scope))) return false;
  return true;
}

/// First 4 bytes of SHA-256(`"<app_user_id>:<rule_id>"`) as a big-endian uint32, mod 100.
int bucketFor(String appUserId, String ruleId) {
  final d = sha256.convert(utf8.encode('$appUserId:$ruleId')).bytes;
  final v = ((d[0] << 24) | (d[1] << 16) | (d[2] << 8) | d[3]) & 0xffffffff;
  return v % 100;
}

/// Evaluates [placement] (as in `/v1/sdk/config`, or null when it is not configured).
Evaluation evaluatePlacement({
  required Map<String, Object?>? placement,
  required Iterable<String> activeEntitlements,
  Map<String, Object?> params = const {},
  Map<String, Object?> user = const {},
  Map<String, Object?> device = const {},
  required String appUserId,
}) {
  if (placement == null || placement['paused'] == true) return Evaluation.allow;
  final scope = <String, Object?>{'params': params, 'user': user, 'device': device};
  final active = activeEntitlements.toSet();
  final rules = placement['rules'];
  if (rules is! List) return Evaluation.allow;
  for (final rule in rules) {
    if (rule is! Map) continue;
    if (rule['paused'] == true) continue;
    final skip = rule['skip_if_entitled'];
    if (skip is List && skip.any(active.contains)) continue;
    if (!matchConditions(rule['conditions'], scope)) continue;
    // The first matching rule wins, whatever its variants say.
    final ruleId = '${rule['id']}';
    final bucket = bucketFor(appUserId, ruleId);
    var acc = 0;
    final variants = rule['variants'];
    if (variants is List) {
      for (final v in variants) {
        if (v is! Map) continue;
        final w = v['weight'];
        acc += w is num ? w.toInt() : 0;
        if (bucket < acc) {
          final paywallId = v['paywall_id'];
          final variantId = v['id'] as String?;
          if (paywallId is! String) return Evaluation(Outcome.holdout, ruleId: ruleId, variantId: variantId);
          return Evaluation(Outcome.paywall, ruleId: ruleId, variantId: variantId, paywallId: paywallId);
        }
      }
    }
    return Evaluation(Outcome.allow, ruleId: ruleId); // weights short of 100, or no variants
  }
  return Evaluation.allow;
}
