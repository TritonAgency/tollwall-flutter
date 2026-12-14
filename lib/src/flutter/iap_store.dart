// Google Play Billing and StoreKit 2 through the in_app_purchase plugin.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

import '../core/native_store.dart';

class IapStore implements NativeStore {
  IapStore(this._iap, this.store) {
    _sub = _iap.purchaseStream.listen(_onUpdates, onError: (Object _) {});
  }

  final InAppPurchase _iap;
  @override
  final String store;

  late final StreamSubscription<List<PurchaseDetails>> _sub;
  final Map<String, Completer<NativeBuyResult>> _pending = {};
  final StreamController<NativePurchase> _unsolicited = StreamController<NativePurchase>.broadcast();
  List<NativePurchase>? _restored;
  DateTime _lastRestoreEvent = DateTime.now();

  @override
  Stream<NativePurchase> get unsolicited => _unsolicited.stream;

  @override
  Future<bool> isAvailable() => _iap.isAvailable();

  NativePurchase _wrap(PurchaseDetails d) {
    final data = d.verificationData.serverVerificationData;
    return NativePurchase(
      storeProductId: d.productID,
      purchaseToken: store == 'play_store' ? data : null,
      signedTransaction: store == 'app_store' && data.isNotEmpty ? data : null,
      transactionId: d.purchaseID,
      restored: d.status == PurchaseStatus.restored,
      handle: d,
    );
  }

  void _onUpdates(List<PurchaseDetails> updates) {
    for (final d in updates) {
      final c = _pending.remove(d.productID);
      switch (d.status) {
        case PurchaseStatus.pending:
          c?.complete(const NativeBuyResult(NativeBuyStatus.pending));
        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          final p = _wrap(d);
          if (c != null) {
            c.complete(NativeBuyResult(NativeBuyStatus.purchased, purchase: p));
          } else if (_restored != null && d.status == PurchaseStatus.restored) {
            _restored!.add(p);
            _lastRestoreEvent = DateTime.now();
          } else {
            _unsolicited.add(p);
          }
        case PurchaseStatus.canceled:
          c?.complete(const NativeBuyResult(NativeBuyStatus.canceled));
          if (d.pendingCompletePurchase) unawaited(_iap.completePurchase(d));
        case PurchaseStatus.error:
          final canceled = d.error?.message.toLowerCase().contains('cancel') ?? false;
          c?.complete(NativeBuyResult(canceled ? NativeBuyStatus.canceled : NativeBuyStatus.error, message: d.error?.message));
          if (d.pendingCompletePurchase) unawaited(_iap.completePurchase(d));
      }
    }
  }

  @override
  Future<NativeBuyResult> buy(String storeProductId, {required bool subscription, required String appUserId}) async {
    final ProductDetailsResponse res;
    try {
      res = await _iap.queryProductDetails({storeProductId});
    } on PlatformException catch (e) {
      return NativeBuyResult(NativeBuyStatus.error, message: e.message);
    }
    final details = res.productDetails.where((p) => p.id == storeProductId).firstOrNull;
    if (details == null) return NativeBuyResult(NativeBuyStatus.error, message: 'The store does not know the product $storeProductId');
    _pending.remove(storeProductId)?.complete(const NativeBuyResult(NativeBuyStatus.canceled));
    final c = _pending[storeProductId] = Completer<NativeBuyResult>();
    try {
      // Subscriptions and one-time unlocks are both non-consumable for the plugin.
      final started = await _iap.buyNonConsumable(purchaseParam: PurchaseParam(productDetails: details));
      if (!started) {
        _pending.remove(storeProductId);
        return const NativeBuyResult(NativeBuyStatus.error, message: 'The store did not start the purchase');
      }
    } on PlatformException catch (e) {
      _pending.remove(storeProductId);
      return NativeBuyResult(NativeBuyStatus.error, message: e.message);
    }
    return c.future;
  }

  @override
  Future<List<NativePurchase>> restorePurchases() async {
    final out = _restored = <NativePurchase>[];
    _lastRestoreEvent = DateTime.now();
    try {
      await _iap.restorePurchases();
      // The plugin delivers restored purchases on the purchase stream: wait until it goes quiet.
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (DateTime.now().isBefore(deadline) && DateTime.now().difference(_lastRestoreEvent) < const Duration(milliseconds: 1500)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    } finally {
      _restored = null;
    }
    return out;
  }

  @override
  Future<void> finish(NativePurchase purchase) async {
    final d = purchase.handle;
    if (d is PurchaseDetails && d.pendingCompletePurchase) await _iap.completePurchase(d);
  }

  Future<void> dispose() async {
    await _sub.cancel();
    await _unsolicited.close();
  }
}
