import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/api.dart' show sdkVersion;
import 'core/config.dart';
import 'core/core.dart';
import 'core/native_store.dart';
import 'core/storage.dart';
import 'events.dart';
import 'flutter/iap_store.dart';
import 'flutter/paywall_page.dart';
import 'models.dart';
import 'options.dart';

/// A product of the project, as the SDK sees it (`/v1/sdk/config`).
typedef TollwallProduct = ProductDef;

/// The TollWall SDK. Call [configure] once at startup, then gate features with [register].
class Tollwall {
  Tollwall._();

  static const String version = sdkVersion;

  static Core? _core;
  static IapStore? _iap;
  static _Lifecycle? _lifecycle;
  static Future<void>? _configuring;
  static final EventHub _hub = EventHub();

  static bool get isConfigured => _core != null;

  /// Sets the SDK up with the project's public key (`tw_pk_test_…` or `tw_pk_live_…`).
  ///
  /// [appUserId] null keeps an anonymous customer, created once and persisted. Returns quickly:
  /// caches load from disk and refresh in the background. Calling it again with the same key does
  /// nothing.
  static Future<void> configure(
    String apiKey, {
    String? appUserId,
    String? userSignature,
    TollwallOptions options = const TollwallOptions(),
    @visibleForTesting http.Client? httpClient,
    @visibleForTesting KeyValueStore? store,
    @visibleForTesting NativeStore? nativeStore,
  }) async {
    if (_configuring != null) await _configuring;
    if (_core != null) {
      if (_core!.apiKey == apiKey) {
        if (appUserId != null && appUserId != _core!.userId) await identify(appUserId, userSignature: userSignature);
        return;
      }
      await _shutdown();
    }
    final c = Completer<void>();
    _configuring = c.future;
    try {
      WidgetsFlutterBinding.ensureInitialized();
      final platform = kIsWeb
          ? 'web'
          : switch (defaultTargetPlatform) {
              TargetPlatform.iOS || TargetPlatform.macOS => 'ios',
              _ => 'android',
            };
      PackageInfo? pkg;
      try {
        pkg = await PackageInfo.fromPlatform();
      } catch (_) {}
      final locale = WidgetsBinding.instance.platformDispatcher.locale;
      final device = <String, Object?>{
        'platform': platform,
        'app_version': pkg?.version,
        'sdk_version': sdkVersion,
        'locale': locale.toLanguageTag(),
        'country': locale.countryCode,
      }..removeWhere((_, v) => v == null || v == '');
      NativeStore? native = nativeStore;
      if (native == null && !kIsWeb && options.storePurchases && platform != 'web') {
        try {
          native = _iap = IapStore(InAppPurchase.instance, platform == 'ios' ? 'app_store' : 'play_store');
        } catch (_) {
          native = null;
        }
      }
      final core = Core(
        apiKey: apiKey,
        options: options,
        store: store ?? _PrefsStore('tollwall.${sha256.convert(utf8.encode(apiKey)).toString().substring(0, 12)}.'),
        httpClient: httpClient ?? http.Client(),
        platform: platform,
        device: () => device,
        clientHeaders: {if (pkg != null && pkg.packageName.isNotEmpty) 'X-Tollwall-App': pkg.packageName},
        newUuid: _uuid,
        nativeStore: native,
        log: Logger(options.logLevel, debugPrint),
        requestedUserId: appUserId,
        requestedSignature: userSignature,
        eventHub: _hub,
      );
      _core = core;
      _lifecycle = _Lifecycle(core);
      WidgetsBinding.instance.addObserver(_lifecycle!);
      await core.start();
    } finally {
      _configuring = null;
      c.complete();
    }
  }

  static Future<void> _shutdown() async {
    if (_lifecycle != null) WidgetsBinding.instance.removeObserver(_lifecycle!);
    _lifecycle = null;
    await _core?.close();
    await _iap?.dispose();
    _core = null;
    _iap = null;
  }

  /// For tests: forgets the configuration.
  @visibleForTesting
  static Future<void> resetForTesting() => _shutdown();

  static Core get _c {
    final c = _core;
    if (c == null) throw const TollwallException('not_configured', 'Call Tollwall.configure() first');
    return c;
  }

  /// The gate. Decides for [placement] and either runs [onFeature] or shows the paywall. With a
  /// paywall, [onFeature] runs once the customer is entitled, or when they close a paywall that is
  /// not gated. If TollWall was never reachable, the feature runs (fail open).
  ///
  /// [params] are available to placement rules as `params.<key>`. The result says what happened
  /// and whether the feature ran; without [onFeature], use `result.featureRan` to decide.
  static Future<RegisterResult> register(
    BuildContext context,
    String placement, {
    Map<String, Object?> params = const {},
    VoidCallback? onFeature,
  }) async {
    final core = _core;
    if (core == null) {
      debugPrint('[Tollwall] WARN register("$placement") before configure(): allowed');
      onFeature?.call();
      return RegisterResult(outcome: RegisterOutcome.error, placement: placement, featureRan: true,
          error: const TollwallException('not_configured', 'Call Tollwall.configure() first'));
    }
    return core.register(placement, params, onFeature, (session) async {
      if (!context.mounted) return null;
      if (kIsWeb) {
        // No web view on the web: open the hosted page in a new tab. The result arrives on return.
        final url = session.url.replaceFirst('embed=webview', 'embed=page');
        await openInBrowser(url);
        return PaywallResult.dismissed;
      }
      return Navigator.of(context, rootNavigator: true).push<PaywallResult>(PageRouteBuilder<PaywallResult>(
        opaque: true,
        fullscreenDialog: true,
        settings: const RouteSettings(name: 'tollwall_paywall'),
        pageBuilder: (_, __, ___) => PaywallPage(session: session, paywallHost: core.options.paywallHost),
        transitionsBuilder: (_, a, __, child) => SlideTransition(
          position: Tween(begin: const Offset(0, 1), end: Offset.zero).chain(CurveTween(curve: Curves.easeOutCubic)).animate(a),
          child: child,
        ),
      ));
    });
  }

  /// Buys [productIdentifier] without a paywall (your own purchase screen). Google Play or the App
  /// Store when the product is sold there, else the test store (test keys) or Stripe web checkout.
  static Future<PurchaseResult> purchase(BuildContext context, String productIdentifier) =>
      _c.purchase(productIdentifier, FlutterPurchaseUi(context));

  /// The customer's entitlements and purchases. Cached for 5 minutes; falls back to the cache
  /// when offline. Throws [TollwallException] when there is no cache and no network.
  static Future<CustomerInfo> customerInfo({bool forceRefresh = false}) => _c.customerInfo(forceRefresh: forceRefresh);

  /// The cached CustomerInfo, or null before the first answer.
  static CustomerInfo? get currentCustomerInfo => _core?.currentCustomerInfo;

  /// Every change of the cached CustomerInfo (null after [reset] until the next answer).
  static Stream<CustomerInfo?> get customerInfoStream => _core?.customerInfoStream ?? const Stream.empty();

  /// From the cache, synchronous. Stays true offline until the cached expiry plus a 3-day grace.
  static bool hasEntitlement(String identifier) => _core?.activeEntitlements().contains(identifier) ?? false;

  /// Paywall, purchase, restore and customer events.
  static Stream<TollwallEvent> get events => _core?.events ?? const Stream.empty();

  /// Calls [listener] with each analytics event the SDK handles, so you can forward it to your
  /// own analytics tool. Synchronous, on the UI isolate, after the SDK handled the event. A
  /// listener that throws is ignored. Works before [configure] too. Returns a function that
  /// removes the listener.
  ///
  /// ```dart
  /// final stop = Tollwall.onEvent((e) => analytics.log(e.name, e.properties));
  /// Tollwall.onEvent(ClarityAdapter(sendCustomEvent: Clarity.sendCustomEvent, setCustomTag: Clarity.setCustomTag).call);
  /// ```
  static void Function() onEvent(TollwallEventListener listener) => _hub.add(listener);

  /// The current customer's id (`$tw_anon:<uuid>` while anonymous).
  static String get appUserId => _c.userId;

  /// Products of the project, from the cached configuration.
  static List<TollwallProduct> get products => _core?.config?.products.values.toList() ?? const [];

  /// Switches to a signed-in customer. An anonymous customer's purchases move to it.
  /// [userSignature] comes from your server; see the README on signed user ids.
  static Future<void> identify(String appUserId, {Map<String, Object?> attributes = const {}, String? userSignature}) =>
      _c.identify(appUserId, attributes: attributes, userSignature: userSignature);

  /// Customer attributes (`user.<key>` in placement rules): string, number or bool; null deletes.
  static Future<void> setAttributes(Map<String, Object?> attributes) => _c.setAttributes(attributes);

  /// Signs out: forgets the customer and starts a new anonymous one.
  static Future<void> reset() => _c.reset();

  /// Re-reads the customer's purchases from the stores (submitting Play / App Store purchases first).
  static Future<CustomerInfo> restore() => _c.restore();

  /// A fresh link to the customer's subscription page. Valid 10 minutes; open it right away.
  static Future<String> manageSubscriptionsUrl() => _c.manageSubscriptionsUrl();

  /// Opens the subscription page in an in-app browser. Throws [TollwallException] on failure.
  static Future<void> openManageSubscriptions() async {
    final url = await _c.manageSubscriptionsUrl();
    if (!await openInBrowser(url)) throw const TollwallException('no_browser', 'No browser could open the page');
  }

  /// Hands the web checkout return deep link to the SDK. True when it was TollWall's.
  static bool handleDeepLink(Uri uri) => _core?.handleReturnUrl(uri.toString()) ?? false;

  /// Sends queued analytics events now.
  static Future<void> flush() async => _core?.flush();
}

class _Lifecycle with WidgetsBindingObserver {
  _Lifecycle(this.core);
  final Core core;
  bool _away = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _away = true;
    } else if (state == AppLifecycleState.resumed && _away) {
      _away = false;
      core.appResumed();
    }
  }
}

class _PrefsStore implements KeyValueStore {
  _PrefsStore(this.prefix);
  final String prefix;
  SharedPreferences? _p;
  Future<SharedPreferences> get _prefs async => _p ??= await SharedPreferences.getInstance();

  @override
  Future<String?> read(String key) async => (await _prefs).getString(prefix + key);
  @override
  Future<void> write(String key, String value) async => (await _prefs).setString(prefix + key, value);
  @override
  Future<void> remove(String key) async => (await _prefs).remove(prefix + key);
}

String _uuid() {
  final r = Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}
