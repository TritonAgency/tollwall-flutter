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
