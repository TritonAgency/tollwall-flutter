# TollWall in FlutterFlow

Add paywalls and subscriptions to a FlutterFlow app with the `tollwall` package and six short
custom actions. You copy the actions from this folder; no other code is needed.

This folder is also a plain Flutter project laid out like FlutterFlow's generated code
(`lib/custom_code/actions/`, the same automatic import header, actions called from `main.dart`
and from a page). CI analyzes it and compiles it for the web (FlutterFlow's Test Mode) on every
change, so the actions below are known to compile against the SDK.

## 1. Add the package

In FlutterFlow: **App Settings > Project Dependencies > Custom Pub Dependencies > Add Pub Dependency**.

Until `tollwall` is on pub.dev, add it from GitHub:

```yaml
tollwall:
  git:
    url: https://github.com/TritonAgency/tollwall-flutter.git
    ref: v0.2.0
```

Once it is on pub.dev, use `tollwall: ^0.1.0` instead. The package brings its own dependencies
(`webview_flutter`, `in_app_purchase`, `url_launcher`, `shared_preferences`, `package_info_plus`,
`http`, `crypto`); if FlutterFlow shows a version conflict for one of them, accept the version it
suggests: `tollwall` accepts a wide range of each.

## 2. Add the custom actions

For each file in [`lib/custom_code/actions/`](lib/custom_code/actions/), create a **Custom Action**
with the same name, paste the code below the `DO NOT REMOVE OR MODIFY THE CODE ABOVE!` line, and set
the arguments and return value:

| Action | Arguments | Returns | Notes |
|---|---|---|---|
| `tollwallConfigure` | none | nothing | Put your public key in the code. Add it to **main.dart > Initial Actions**. |
| `tollwallRegister` | `placement` (String) | Boolean | Turn on **Include BuildContext**. True: run the paid feature. |
| `tollwallHasEntitlement` | `entitlement` (String) | Boolean | For example `pro`. |
| `tollwallRestore` | none | Boolean | For a "Restore purchases" button. |
| `tollwallIdentify` | `userId` (String) | nothing | Optional, after sign-in. Use the auth user id. |
| `tollwallManageSubscription` | none | nothing | Opens the subscription page (change or cancel). |

Each file only needs this import below the marker line:

```dart
import 'package:tollwall/tollwall.dart';
```

The two you need first:

```dart
const _tollwallPublicKey = 'tw_pk_test_REPLACE_ME';

Future tollwallConfigure() async {
  await Tollwall.configure(_tollwallPublicKey);
}
```

```dart
Future<bool> tollwallRegister(BuildContext context, String placement) async {
  final result = await Tollwall.register(context, placement);
  return result.featureRan;
}
```

## 3. Use them in an action flow

On the button of a paid feature (for example "Export PDF"):

1. **Custom Action** `tollwallRegister`, placement `export_pdf`, output variable `allowed`.
2. **Conditional Action**: if `allowed` is true, run the feature's actions.

TollWall decides whether to show the paywall from the placement's rules in the dashboard. A
customer who already paid goes straight through; if TollWall cannot be reached on the very first
start, the feature runs instead of locking the customer out.

To show or hide "Pro" parts of a page, call `tollwallHasEntitlement` with `pro` on page load and
store the result in a page or app state variable.

## 4. Test it

- Use the **test** public key (`tw_pk_test_…`): purchases go through the built-in test store, with a
  native "Test purchase" sheet and no real charge.
- Test the paywall on a phone or emulator (**Local Run**, a downloaded APK, or a device build).
  FlutterFlow's web **Test Mode** has no in-app web view: there `tollwallRegister` opens the paywall
  page in a new browser tab and returns false for a gated paywall.
- Before you publish, replace the key with the `tw_pk_live_…` key.

## Store purchases

With a live key, products sold through Stripe open a secure web checkout. Products you also sell
through Google Play or the App Store (set the store product id on the product in the TollWall
dashboard and connect the store) are bought through the store and confirmed by TollWall. For a
Google Play product whose id differs from the TollWall identifier, configure with
`TollwallOptions(storeProductIds: {'pro_monthly': 'your.play.id'})`.

More: [tollwall.com/docs/flutterflow](https://tollwall.com/docs/flutterflow) and the
[package README](../README.md).
