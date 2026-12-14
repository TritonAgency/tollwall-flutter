// The device's own store (Google Play Billing or StoreKit), seen from the core. Pure Dart; the
// Flutter implementation is lib/src/flutter/iap_store.dart.

/// A purchase the device's store reported.
class NativePurchase {
  const NativePurchase({
    required this.storeProductId,
    this.purchaseToken,
    this.signedTransaction,
    this.transactionId,
    this.restored = false,
    this.handle,
  });

  /// The store's product id (Play product id or App Store product id).
  final String storeProductId;

  /// Google Play purchase token.
  final String? purchaseToken;

  /// StoreKit 2 `Transaction.jwsRepresentation`.
  final String? signedTransaction;

  /// App Store transaction id (numeric string).
  final String? transactionId;
  final bool restored;

  /// The plugin's own object, handed back to [NativeStore.finish].
  final Object? handle;
}

enum NativeBuyStatus { purchased, canceled, pending, error }

class NativeBuyResult {
  const NativeBuyResult(this.status, {this.purchase, this.message});
  final NativeBuyStatus status;
  final NativePurchase? purchase;
  final String? message;
}

abstract class NativeStore {
  /// `play_store` or `app_store`.
  String get store;

  Future<bool> isAvailable();

  /// Starts the store's purchase sheet and waits for its outcome.
  Future<NativeBuyResult> buy(String storeProductId, {required bool subscription, required String appUserId});

  /// The customer's current purchases (Play: owned items; StoreKit: current entitlements).
  Future<List<NativePurchase>> restorePurchases();

  /// Tells the store the purchase was delivered (acknowledge / finish transaction).
  Future<void> finish(NativePurchase purchase);

  /// Purchases that arrive outside [buy]: renewals, offer codes, purchases made while the app was closed.
  Stream<NativePurchase> get unsolicited;
}
