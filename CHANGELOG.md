## 0.1.1

- Google Play purchases use the product's `play_store_product_id` from the TollWall configuration.
  `storeProductIds` still wins when set; products without a Play id still fall back to the TollWall
  identifier.
- A store purchase started from a paywall sends its `paywall_id`, `placement` and `variant_id` on
  `POST /v1/sdk/receipts`, like the web checkout. Restores and purchases that arrive on their own do not.
- The example app reads its key from `--dart-define=TOLLWALL_KEY=...` (placeholder by default).

## 0.1.0

First release.

- `Tollwall.configure`, `register` (placement evaluation on the device, shared fixtures), hosted
  paywall in a WebView with the page bridge, native test purchase sheet, Stripe web checkout with
  return link and resume polling.
- Google Play and App Store purchases through `in_app_purchase`, sent to `POST /v1/sdk/receipts`
  (Play: purchase token; App Store: StoreKit 2 signed transaction).
- `customerInfo`, `customerInfoStream`, `hasEntitlement` with offline grace, `identify`,
  `setAttributes`, `reset`, `purchase`, `restore`, `manageSubscriptionsUrl`,
  `openManageSubscriptions`, `handleDeepLink`, `events`.
- Signed user ids (`userSignature`, `userSignatureProvider`).
- FlutterFlow custom actions, compiled in CI.
