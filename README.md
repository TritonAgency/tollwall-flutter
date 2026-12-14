# TollWall Flutter SDK

Paywalls, subscriptions and entitlements for Flutter and FlutterFlow apps, powered by
[TollWall](https://tollwall.com). You set up products, paywalls and placements in the TollWall
dashboard; the app wraps each paid feature in one call, and TollWall decides whether to show a
paywall, takes the purchase and answers "what does this customer own right now".

- Android and iOS, Flutter 3.27 or newer; FlutterFlow through [custom actions](flutterflow/README.md)
- Decides on the device from a cached configuration: instant, and it works offline
- Fails open: if TollWall was never reachable, the feature runs
- Hosted paywall in a WebView, follows the system dark mode
- Built-in test store for development; Stripe web checkout; Google Play and App Store purchases
  through `in_app_purchase`
- Same placement rules as every TollWall SDK, tested against the shared fixtures
- MIT licensed

## Install

Until the package is on pub.dev, install it from GitHub:

```yaml
dependencies:
  tollwall:
    git:
      url: https://github.com/TritonAgency/tollwall-flutter.git
      ref: v0.2.0
```

Once published: `flutter pub add tollwall`.

Android: the app needs `<uses-permission android:name="android.permission.INTERNET" />` in
`android/app/src/main/AndroidManifest.xml` (new Flutter apps only have it in debug builds).

## Quickstart

```dart
import 'package:tollwall/tollwall.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Tollwall.configure('tw_pk_test_...'); // the project's public key
  runApp(const MyApp());
}
```

Gate a feature. `onFeature` runs when the customer may use it:

```dart
await Tollwall.register(context, 'export_pdf', params: {'pages': pages}, onFeature: exportPdf);
```

`register` also returns what happened (`allowed`, `holdout`, `purchased`, `restored`, `declined`,
`error`) and `featureRan`, so you can use it without a callback:

```dart
final result = await Tollwall.register(context, 'export_pdf');
if (result.featureRan) exportPdf();
```

Show the customer's status:

```dart
if (Tollwall.hasEntitlement('pro')) { /* from the cache, synchronous */ }

StreamBuilder<CustomerInfo?>(
  stream: Tollwall.customerInfoStream,
  builder: (context, _) => Text(Tollwall.hasEntitlement('pro') ? 'Pro' : 'Free'),
);
final info = await Tollwall.customerInfo(); // refreshes when older than 5 minutes
```

Sign in, sign out, restore, manage:

```dart
await Tollwall.identify('user_123', attributes: {'plan': 'team'}); // the anonymous customer is aliased
await Tollwall.reset();                                            // sign out: a new anonymous customer
final restored = await Tollwall.restore();
await Tollwall.openManageSubscriptions();                          // change or cancel, in an in-app browser
```

Your own purchase screen instead of a paywall:

```dart
final r = await Tollwall.purchase(context, 'pro_monthly');
if (r.isPurchased) { ... }
```

Events (paywall shown and closed, purchase started, completed, canceled, failed, restore,
customer updated):

```dart
Tollwall.events.listen((e) {
  if (e is PurchaseCompleted) analytics.log('purchase', e.productIdentifier);
});
```

### Use your own analytics

`Tollwall.onEvent` hands you each analytics event right after the SDK handled it, so you can send
it to any tool from the app. It runs synchronously on the UI isolate, works before `configure`, and
a listener that throws is ignored: it never blocks a paywall or a purchase.

```dart
final stop = Tollwall.onEvent((e) => analytics.log(e.name, e.properties));
stop(); // later, to remove it
```

`e.name` is one of `placement_registered`, `paywall_open`, `paywall_close`, `paywall_decline`,
`holdout`, `purchase_start`, `purchase_cancel`, `purchase_fail`, `purchase_complete`, `restore`,
or `entitlements_changed` (the customer's active entitlements changed; not sent for the first
load). `e.properties` is a flat map; a key is left out when unknown: `placement`, `paywall_id`,
`variant_id`, `rule_id`, `product_identifier`, `environment` (`test` or `live`), and
`entitlements` (comma-separated active entitlement ids) on `entitlements_changed`,
`purchase_complete` and `restore`. It never contains the customer id.

Microsoft Clarity: pass your Clarity SDK's two functions (TollWall does not depend on
`clarity_flutter`). Each property becomes a custom tag `tollwall_<key>`, then the event is sent as
`tollwall_<name>`, the same names TollWall uses server-side:

```dart
import 'package:clarity_flutter/clarity_flutter.dart';

Tollwall.onEvent(ClarityAdapter(sendCustomEvent: Clarity.sendCustomEvent, setCustomTag: Clarity.setCustomTag).call);
```

### Customer ids and user signatures

A public key ships inside the app, so anyone can extract it: with a key alone, the `appUserId` is
the only credential. Use ids that cannot be guessed (the anonymous `$tw_anon:<uuid>` ids the SDK
makes, or your auth provider's user id), or sign them.

A **user signature** is `hex(HMAC-SHA256(signing secret, appUserId))`. **Your server** computes it
(the signing secret comes from the TollWall dashboard) and hands it to the app after sign-in. Never
compute it in the app.

```dart
await Tollwall.identify('user_123', userSignature: signatureFromYourServer);

// or let the SDK ask when it needs one (asked once, then remembered):
TollwallOptions(userSignatureProvider: (appUserId) => myApi.tollwallSignature(appUserId));
```

When a project requires signatures and one is missing or wrong, the SDK keeps working from its
cache, logs one warning, and the calls that need the server throw `TollwallUserSignatureException`.

### Purchases: which store is used

| Product sold through | What happens |
|---|---|
| Google Play (Android) / App Store (iOS) | The store's own purchase sheet (`in_app_purchase`); the SDK sends the purchase to `POST /v1/sdk/receipts` and TollWall confirms it with Google or Apple. |
| Stripe | Web checkout in an in-app browser tab. When the customer comes back, the SDK re-reads the customer for up to a minute until the entitlement shows. |
| Test store (`tw_pk_test_` keys) | A native "Test purchase" sheet, labeled TEST. No real charge. |

A product is bought through Google Play or the App Store when its `stores` in the TollWall
configuration include `play_store` / `app_store` (set the store product id on the product and
connect the store in the dashboard). Store product ids come from the configuration
(`app_store_product_id`, `play_store_product_id`). For Google Play, an entry in `storeProductIds`
wins when you set one, and a product without a Play product id falls back to its TollWall
identifier (projects set up before API support for `play_store_product_id`):

```dart
TollwallOptions(storeProductIds: {'pro_monthly': 'com.example.pro.monthly'})
```

`restore()` first sends the customer's current store purchases, then asks TollWall to re-read
every store. Store purchases that arrive outside a purchase flow (for example App Store offer codes) are sent
when the app next runs. Set `storePurchases: false` to always use the web checkout.

### Return link after a web checkout (optional)

Without a return link, the customer closes the checkout tab when the result page says so, and the
SDK picks up the purchase when the app comes back. With one, the result page sends them back to
the app by itself:

1. Add the link (for example `myapp://tollwall`) as an allowed return URL prefix in the dashboard.
2. Pass it: `TollwallOptions(returnUrl: 'myapp://tollwall')`.
3. Register the scheme for your app (Android intent filter, iOS URL type) and pass incoming links
   to `Tollwall.handleDeepLink(uri)` from your deep link handler (for example `app_links`). It
   returns true when the link was TollWall's.

## API reference

| Call | What it does |
|---|---|
| `configure(apiKey, {appUserId, userSignature, options})` | Sets the SDK up. Caches load and refresh in the background. |
| `register(context, placement, {params, onFeature})` | The gate. Runs `onFeature` or shows the paywall. Returns `RegisterResult`. |
| `purchase(context, productIdentifier)` | Buys without a paywall. Returns `PurchaseResult` (`purchased`, `canceled`, `pending`, `failed`). |
| `customerInfo({forceRefresh})` | Entitlements and purchases. Cached 5 minutes; the cache when offline. |
| `currentCustomerInfo`, `customerInfoStream` | The cached `CustomerInfo` and its changes. |
| `hasEntitlement(identifier)` | From the cache. Stays true offline until the cached expiry plus 3 days. |
| `identify(appUserId, {attributes, userSignature})` | Switches to a signed-in customer. |
| `setAttributes(map)` | Customer attributes (`user.<key>` in placement rules). `null` deletes a key. |
| `reset()` | Signs out: a new anonymous customer. |
| `restore()` | Re-reads the customer's purchases from the stores. |
| `manageSubscriptionsUrl()`, `openManageSubscriptions()` | A fresh, short-lived link to the subscription page; or open it. |
| `handleDeepLink(uri)` | Hands over the web checkout return link. |
| `events` | Stream of `TollwallEvent`s. |
| `onEvent(listener)` | Analytics events for your own tools (see below). Returns a function that removes the listener. |
| `appUserId`, `products`, `isConfigured`, `version`, `flush()` | |

`TollwallOptions`: `returnUrl`, `logLevel` (default `warn`), `customerInfoStaleness` (5 min),
`configStaleness` (5 min), `offlineGrace` (3 days), `requestTimeout` (5 s), `userSignatureProvider`,
`storePurchases` (true), `storeProductIds`, `apiBaseUrl`, `paywallHost`.

Errors are `TollwallException(code, message)`: an API error code such as `product_not_found`,
`network`, `timeout` or `not_configured`.

### What `register` decides

1. The placement is evaluated on the device against the cached configuration, the customer's
   active entitlements, `params`, the customer attributes and the device (`platform`,
   `app_version`, `sdk_version`, `locale`, `country`).
2. No matching rule, an unknown placement or a holdout: the feature runs.
3. A matching rule with a paywall: the paywall opens. A purchase or restore that grants an
   entitlement closes it and runs the feature. Closing it runs the feature only when the paywall
   is not gated.
4. No configuration at all (first start with no network): the feature runs.
5. The paywall page fails to load: a native error state offers "Try again" and "Not now". It never
   grants a gated feature.

When the cached customer is older than five minutes and the decision would be a paywall, the SDK
re-reads the customer first, so someone who bought on another device is not asked again.

## How it works

- The paywall is `https://pay.tollwall.com/p/<paywall>?pk&user&embed=webview&placement` in a
  WebView. The page talks to the SDK through the `TollwallAndroid` JavaScript channel (`ready`,
  `purchase`, `restore`, `close`, `open_url`); the SDK answers with
  `window.tollwall.receive({ type: "state", purchasing, error })`. Navigation is locked to
  `pay.tollwall.com`; other https links open outside the app.
- Analytics events are batched, persisted (at most 200, 7 days) and sent in the background.
- Storage: `shared_preferences`, one key prefix per API key (configuration with its ETag, the
  customer, the anonymous id, queued events).
- Web (FlutterFlow Test Mode): there is no WebView, so a paywall opens as a page in a new tab.
- Dependencies (all BSD-3-Clause): `webview_flutter`, `in_app_purchase`, `url_launcher`,
  `shared_preferences`, `package_info_plus`, `http`, `crypto`.

## FlutterFlow

See [flutterflow/README.md](flutterflow/README.md): six copy-paste custom actions
(`tollwallConfigure`, `tollwallRegister`, `tollwallHasEntitlement`, `tollwallRestore`,
`tollwallIdentify`, `tollwallManageSubscription`), compiled in CI inside a project laid out like
FlutterFlow's generated code.

## Example app

[`example/`](example/) gates one button with the `premium_feature` placement. It reads your
project's public **test** key (`tw_pk_test_…`, from the dashboard) at build time; nothing is
embedded in the repository:

```sh
cd example && flutter run --dart-define=TOLLWALL_KEY=tw_pk_test_...
```

Without the define the app runs on the placeholder `tw_pk_test_REPLACE_ME`: the SDK fails open and
the paywall does not load. The project needs a `premium_feature` placement and a paywall.

## Verified on device

Release build of the example on an Android 16 (API 36) emulator, against the live TollWall test
environment, on 2026-12-14. Screenshots are in [`docs/screenshots/`](docs/screenshots/).

- Fresh anonymous customer, "Free plan" (01). "Premium feature" opens the gated paywall with the
  live configuration (02).
- "Continue" opens the native test purchase sheet (03); "Simulate purchase" closes the paywall,
  runs the feature and shows "Pro: active" (04). The dashboard API showed the customer with `pro`
  active, the test purchase attributed to the paywall and placement, and the SDK's analytics
  events.
- "Manage subscription" opens the subscription page in a Custom Tab (05).
- "Reset" starts a new, free anonymous customer (06). Dark mode paywall (07). Closing the gated
  paywall without buying does not run the feature (08).

Found and fixed during this run: apps built on the new `material_ui` package have no Flutter
`MaterialLocalizations`, which made the bottom sheet crash; the test purchase sheet now uses its
own route (covered by a widget test).

Not exercised on a device: Google Play and App Store purchases (tested with a fake store; the
emulator has no Play Store account), Stripe checkout and the return link (the test project has no
Stripe key), signed user ids, the offline paths, and iOS. Those are covered by unit tests only.

![Paywall](docs/screenshots/02-paywall-light.png)
![Test purchase sheet](docs/screenshots/03-test-purchase-sheet.png)

## Development

```sh
flutter pub get
flutter analyze
flutter test                      # includes the shared placement fixtures
(cd flutterflow && flutter build web)
(cd example && flutter build apk --debug)
```

Publishing to pub.dev (needs the publisher's Google account): `dart pub publish` from a checkout
of the release tag. `dart pub publish --dry-run` runs in CI.

## License

[MIT](LICENSE). Copyright (c) 2026 Triton Agency.
