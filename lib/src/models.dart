// Public types of the TollWall SDK. Wire fields are snake_case JSON; Dart fields are camelCase.

/// One entitlement of a customer, active or not.
class EntitlementInfo {
  const EntitlementInfo({
    required this.identifier,
    required this.active,
    this.productIdentifier,
    required this.store,
    this.periodType,
    this.purchasedAt,
    this.expiresAt,
    this.willRenew = false,
  });

  final String identifier;
  final bool active;

  /// Null for a granted entitlement.
  final String? productIdentifier;

  /// `stripe`, `play_store`, `app_store`, `test` or `granted`.
  final String store;

  /// `normal` or `trial`.
  final String? periodType;
  final DateTime? purchasedAt;

  /// Null for a lifetime purchase or grant.
  final DateTime? expiresAt;
  final bool willRenew;

  static EntitlementInfo fromJson(String identifier, Map<String, Object?> j) => EntitlementInfo(
        identifier: identifier,
        active: j['active'] == true,
        productIdentifier: j['product_identifier'] as String?,
        store: (j['store'] as String?) ?? 'unknown',
        periodType: j['period_type'] as String?,
        purchasedAt: _date(j['purchased_at']),
        expiresAt: _date(j['expires_at']),
        willRenew: j['will_renew'] == true,
      );

  @override
  bool operator ==(Object other) =>
      other is EntitlementInfo &&
      other.identifier == identifier &&
      other.active == active &&
      other.productIdentifier == productIdentifier &&
      other.store == store &&
      other.periodType == periodType &&
      other.purchasedAt == purchasedAt &&
      other.expiresAt == expiresAt &&
      other.willRenew == willRenew;

  @override
  int get hashCode => Object.hash(identifier, active, productIdentifier, store, periodType, purchasedAt, expiresAt, willRenew);
}

/// One purchase of a customer.
class PurchaseInfo {
  const PurchaseInfo({
    required this.id,
    required this.productIdentifier,
    required this.store,
    required this.status,
    this.periodType,
    this.purchasedAt,
    this.expiresAt,
    this.willRenew = false,
  });

  final String id;
  final String productIdentifier;
  final String store;

  /// `active`, `canceled`, `in_grace`, `paused`, `expired` or `refunded`.
  final String status;
  final String? periodType;
  final DateTime? purchasedAt;
  final DateTime? expiresAt;
  final bool willRenew;

  static PurchaseInfo fromJson(Map<String, Object?> j) => PurchaseInfo(
        id: (j['id'] as String?) ?? '',
        productIdentifier: (j['product_identifier'] as String?) ?? '',
        store: (j['store'] as String?) ?? 'unknown',
        status: (j['status'] as String?) ?? 'unknown',
        periodType: j['period_type'] as String?,
        purchasedAt: _date(j['purchased_at']),
        expiresAt: _date(j['expires_at']),
        willRenew: j['will_renew'] == true,
      );

  @override
  bool operator ==(Object other) =>
      other is PurchaseInfo &&
      other.id == id &&
      other.productIdentifier == productIdentifier &&
      other.store == store &&
      other.status == status &&
      other.periodType == periodType &&
      other.purchasedAt == purchasedAt &&
      other.expiresAt == expiresAt &&
      other.willRenew == willRenew;

  @override
  int get hashCode => Object.hash(id, productIdentifier, store, status, periodType, purchasedAt, expiresAt, willRenew);
}

/// What a customer owns right now (`CustomerInfo` in the TollWall API).
class CustomerInfo {
  const CustomerInfo({
    required this.appUserId,
    required this.environment,
    required this.entitlements,
    required this.activeEntitlements,
    required this.purchases,
    this.asOf,
  });

  final String appUserId;

  /// `test` or `live`.
  final String environment;

  /// Every entitlement the customer has or had, by identifier.
  final Map<String, EntitlementInfo> entitlements;

  /// Identifiers of the entitlements that grant access right now.
  final List<String> activeEntitlements;
  final List<PurchaseInfo> purchases;
  final DateTime? asOf;

  /// True when any active entitlement comes from a subscription that is still running.
  bool get hasActiveSubscription => purchases.any((p) => p.expiresAt != null && (p.status == 'active' || p.status == 'canceled' || p.status == 'in_grace'));

  bool isActive(String entitlement) => activeEntitlements.contains(entitlement);

  /// Parses an API response. Null when [json] is not a CustomerInfo.
  static CustomerInfo? fromJson(Object? json, [String? fallbackUserId]) {
    if (json is! Map) return null;
    final j = json.cast<String, Object?>();
    final id = (j['app_user_id'] as String?) ?? fallbackUserId;
    if (id == null) return null;
    final ents = <String, EntitlementInfo>{};
    final rawEnts = j['entitlements'];
    if (rawEnts is Map) {
      rawEnts.forEach((k, v) {
        if (k is String && v is Map) ents[k] = EntitlementInfo.fromJson(k, v.cast<String, Object?>());
      });
    }
    final active = <String>[];
    final rawActive = j['active_entitlements'];
    if (rawActive is List) {
      for (final a in rawActive) {
        if (a is String) active.add(a);
      }
    }
    final purchases = <PurchaseInfo>[];
    final rawPurchases = j['purchases'];
    if (rawPurchases is List) {
      for (final p in rawPurchases) {
        if (p is Map) purchases.add(PurchaseInfo.fromJson(p.cast<String, Object?>()));
      }
    }
    return CustomerInfo(
      appUserId: id,
      environment: (j['environment'] as String?) ?? 'test',
      entitlements: Map.unmodifiable(ents),
      activeEntitlements: List.unmodifiable(active),
      purchases: List.unmodifiable(purchases),
      asOf: _date(j['as_of']),
    );
  }

  /// Same content, ignoring [asOf].
  bool sameAs(CustomerInfo? other) {
    if (other == null) return false;
    if (other.appUserId != appUserId || other.environment != environment) return false;
    if (other.activeEntitlements.length != activeEntitlements.length) return false;
    for (var i = 0; i < activeEntitlements.length; i++) {
      if (other.activeEntitlements[i] != activeEntitlements[i]) return false;
    }
    if (other.entitlements.length != entitlements.length) return false;
    for (final e in entitlements.entries) {
      if (other.entitlements[e.key] != e.value) return false;
    }
    if (other.purchases.length != purchases.length) return false;
    for (var i = 0; i < purchases.length; i++) {
      if (other.purchases[i] != purchases[i]) return false;
    }
    return true;
  }
}

DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v) : null;

/// An API or SDK failure. [code] is the API error code (such as `product_not_found`), or
/// `network`, `timeout`, `not_configured`, `no_context`, `store_unavailable`.
class TollwallException implements Exception {
  const TollwallException(this.code, this.message, {this.status = 0});

  final String code;
  final String message;

  /// HTTP status, 0 when the request never got an answer.
  final int status;

  @override
  String toString() => 'TollwallException($code): $message';
}

/// The API refused the request because of the user signature: [code] is `invalid_user_signature`
/// or `user_signature_required`.
class TollwallUserSignatureException extends TollwallException {
  const TollwallUserSignatureException(super.code, super.message, {super.status});
}

/// How a [Tollwall.register] call ended.
enum RegisterOutcome {
  /// No paywall applies: the feature ran.
  allowed,

  /// The customer is in a holdout group of an experiment: the feature ran.
  holdout,

  /// The customer bought on the paywall: the feature ran.
  purchased,

  /// The customer restored a purchase on the paywall: the feature ran.
  restored,

  /// The customer closed the paywall. The feature ran only if the paywall is not gated.
  declined,

  /// Something failed and the SDK failed open: the feature ran.
  error,
}

/// The result of [Tollwall.register].
class RegisterResult {
  const RegisterResult({
    required this.outcome,
    required this.placement,
    required this.featureRan,
    this.paywallId,
    this.variantId,
    this.error,
  });

  final RegisterOutcome outcome;
  final String placement;

  /// Whether the feature callback ran (or, without a callback, whether the feature may run).
  final bool featureRan;
  final String? paywallId;
  final String? variantId;
  final Object? error;

  @override
  String toString() => 'RegisterResult(${outcome.name}, featureRan: $featureRan)';
}

/// The result of [Tollwall.purchase].
enum PurchaseStatus { purchased, canceled, pending, failed }

class PurchaseResult {
  const PurchaseResult(this.status, {this.customerInfo, this.error});

  final PurchaseStatus status;
  final CustomerInfo? customerInfo;
  final TollwallException? error;

  bool get isPurchased => status == PurchaseStatus.purchased;

  @override
  String toString() => 'PurchaseResult(${status.name}${error == null ? '' : ', ${error!.code}'})';
}

/// The paywall a placement opened.
class PaywallInfo {
  const PaywallInfo({required this.placement, required this.paywallId, this.ruleId, this.variantId, required this.gated});

  final String placement;
  final String paywallId;
  final String? ruleId;
  final String? variantId;
  final bool gated;
}

/// How a paywall closed.
enum PaywallResult { purchased, restored, dismissed }

/// Everything the SDK reports through [Tollwall.events].
sealed class TollwallEvent {
  const TollwallEvent();
}

class PaywallPresented extends TollwallEvent {
  const PaywallPresented(this.paywall);
  final PaywallInfo paywall;
}

class PaywallDismissed extends TollwallEvent {
  const PaywallDismissed(this.paywall, this.result);
  final PaywallInfo paywall;
  final PaywallResult result;
}

class PurchaseStarted extends TollwallEvent {
  const PurchaseStarted(this.productIdentifier);
  final String productIdentifier;
}

class PurchaseCompleted extends TollwallEvent {
  const PurchaseCompleted(this.productIdentifier, this.customerInfo);
  final String productIdentifier;
  final CustomerInfo customerInfo;
}

class PurchaseCanceled extends TollwallEvent {
  const PurchaseCanceled(this.productIdentifier);
  final String productIdentifier;
}

class PurchaseFailed extends TollwallEvent {
  const PurchaseFailed(this.productIdentifier, this.error);
  final String productIdentifier;
  final TollwallException error;
}

class RestoreCompleted extends TollwallEvent {
  const RestoreCompleted(this.customerInfo);
  final CustomerInfo customerInfo;
}

class CustomerInfoUpdated extends TollwallEvent {
  const CustomerInfoUpdated(this.customerInfo);
  final CustomerInfo customerInfo;
}
