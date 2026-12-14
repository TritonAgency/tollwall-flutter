/// How much the SDK logs (through `debugPrint`, tag `[Tollwall]`).
enum TollwallLogLevel { none, error, warn, info, debug }

/// Asks your server for the user signature of [appUserId]: `hex(HMAC-SHA256(signing secret, appUserId))`.
/// Return null when there is none. Never compute it in the app.
typedef UserSignatureProvider = Future<String?> Function(String appUserId);

class TollwallOptions {
  const TollwallOptions({
    this.returnUrl,
    this.logLevel = TollwallLogLevel.warn,
    this.customerInfoStaleness = const Duration(minutes: 5),
    this.configStaleness = const Duration(minutes: 5),
    this.offlineGrace = const Duration(days: 3),
    this.requestTimeout = const Duration(seconds: 5),
    this.userSignatureProvider,
    this.storePurchases = true,
    this.storeProductIds = const {},
    this.apiBaseUrl = 'https://api.tollwall.com',
    this.paywallHost = 'pay.tollwall.com',
  });

  /// Deep link the web checkout returns to, such as `myapp://tollwall`. Add it as an allowed
  /// return URL prefix in the TollWall dashboard.
  final String? returnUrl;
  final TollwallLogLevel logLevel;

  /// How long a cached CustomerInfo counts as fresh.
  final Duration customerInfoStaleness;

  /// How long the cached project configuration counts as fresh.
  final Duration configStaleness;

  /// How long past its cached expiry an entitlement stays active while TollWall is unreachable.
  final Duration offlineGrace;

  /// Timeout of each request, and how long `register` waits for the network before failing open.
  final Duration requestTimeout;
  final UserSignatureProvider? userSignatureProvider;

  /// Buy through Google Play or the App Store when the product is sold there (its `stores` in the
  /// TollWall configuration). When false, or for other products, the web checkout is used.
  final bool storePurchases;

  /// Google Play product ids by TollWall product identifier, for products whose Play id differs
  /// from the TollWall identifier. App Store ids come from the TollWall configuration.
  final Map<String, String> storeProductIds;
  final String apiBaseUrl;
  final String paywallHost;
}
