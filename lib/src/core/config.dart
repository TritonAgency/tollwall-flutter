// The project configuration (`GET /v1/sdk/config`) and URL helpers. Pure Dart.
import 'dart:convert';

class ProductDef {
  const ProductDef({
    required this.identifier,
    required this.name,
    required this.type,
    this.priceFormatted,
    this.pricePeriod,
    this.entitlements = const [],
    this.stores = const [],
    this.appStoreProductId,
    this.playStoreProductId,
  });

  final String identifier;
  final String name;

  /// `subscription` or `one_time`.
  final String type;
  final String? priceFormatted;
  final String? pricePeriod;
  final List<String> entitlements;
  final List<String> stores;
  final String? appStoreProductId;

  /// Not sent by the API today; read when it appears.
  final String? playStoreProductId;

  static ProductDef? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['identifier'];
    if (id is! String) return null;
    final price = json['price'] is Map ? json['price'] as Map : const {};
    List<String> strings(Object? v) => v is List ? v.whereType<String>().toList() : const [];
    return ProductDef(
      identifier: id,
      name: (json['name'] as String?) ?? id,
      type: (json['type'] as String?) ?? 'subscription',
      priceFormatted: price['formatted'] as String?,
      pricePeriod: price['formatted_period'] as String?,
      entitlements: strings(json['entitlements']),
      stores: strings(json['stores']),
      appStoreProductId: json['app_store_product_id'] as String?,
      playStoreProductId: json['play_store_product_id'] as String?,
    );
  }
}

class PaywallDef {
  const PaywallDef({required this.id, required this.identifier, required this.gated, required this.url, this.closeButton = true});

  final String id;
  final String identifier;
  final bool gated;
  final String url;
  final bool closeButton;
}

class SdkConfig {
  SdkConfig._(this.raw, this.products, this.paywalls, this.placements, this.signedUserIdsRequired, this.environment);

  final Map<String, Object?> raw;
  final Map<String, ProductDef> products;
  final Map<String, PaywallDef> paywalls;
  final Map<String, Map<String, Object?>> placements;
  final bool signedUserIdsRequired;
  final String environment;

  static SdkConfig? parse(String? body) {
    if (body == null) return null;
    try {
      final j = jsonDecode(body);
      if (j is! Map) return null;
      final m = j.cast<String, Object?>();
      if (m['placements'] is! List) return null;
      final products = <String, ProductDef>{};
      for (final p in (m['products'] as List?) ?? const []) {
        final def = ProductDef.fromJson(p);
        if (def != null) products[def.identifier] = def;
      }
      final paywalls = <String, PaywallDef>{};
      for (final p in (m['paywalls'] as List?) ?? const []) {
        if (p is Map && p['id'] is String && p['url'] is String) {
          paywalls[p['id'] as String] = PaywallDef(
            id: p['id'] as String,
            identifier: (p['identifier'] as String?) ?? '',
            gated: p['gated'] == true,
            url: p['url'] as String,
            closeButton: p['close_button'] != false,
          );
        }
      }
      final placements = <String, Map<String, Object?>>{};
      for (final p in m['placements'] as List) {
        if (p is Map && p['name'] is String) placements[p['name'] as String] = p.cast<String, Object?>();
      }
      return SdkConfig._(m, products, paywalls, placements, m['signed_user_ids_required'] == true,
          (m['environment'] as String?) ?? 'test');
    } catch (_) {
      return null;
    }
  }
}

class PaywallUrls {
  /// The hosted paywall URL with the query the page expects (spec section 5).
  static String build(String base, String apiKey, String appUserId, String? placement, String? returnUrl, {String embed = 'webview'}) {
    final q = <String>[];
    void add(String name, String? value) {
      if (value == null || value.isEmpty) return;
      q.add('$name=${Uri.encodeComponent(value)}');
    }

    add('pk', apiKey);
    add('user', appUserId);
    add('embed', embed);
    add('placement', placement);
    add('return_url', returnUrl);
    return base + (base.contains('?') ? '&' : '?') + q.join('&');
  }

  /// True for an https URL on exactly [host] (default port, no user info).
  static bool isOnHost(String? url, String host) {
    final u = url == null ? null : Uri.tryParse(url);
    if (u == null) return false;
    return u.scheme == 'https' && u.host.toLowerCase() == host.toLowerCase() && (!u.hasPort || u.port == 443) && u.userInfo.isEmpty;
  }

  static bool isHttps(String? url) {
    final u = url == null ? null : Uri.tryParse(url);
    return u != null && u.scheme == 'https' && u.host.isNotEmpty;
  }

  /// Whether [url] is the checkout return deep link [returnUrl] (same prefix on a boundary).
  /// Returns the `tollwall` query value (`success`, `canceled`), "" when it has none, or null when
  /// the URL is not ours.
  static String? returnOutcome(String? url, String? returnUrl) {
    if (url == null || url.isEmpty || returnUrl == null || returnUrl.isEmpty) return null;
    if (!url.startsWith(returnUrl)) return null;
    final rest = url.substring(returnUrl.length);
    if (rest.isNotEmpty && !'?/#&'.contains(rest[0])) return null;
    final qi = url.indexOf('?');
    if (qi < 0) return '';
    var query = url.substring(qi + 1);
    final hi = query.indexOf('#');
    if (hi >= 0) query = query.substring(0, hi);
    for (final pair in query.split('&')) {
      final eq = pair.indexOf('=');
      final name = eq < 0 ? pair : pair.substring(0, eq);
      if (name == 'tollwall') return eq < 0 ? '' : pair.substring(eq + 1);
    }
    return '';
  }
}

/// A message from the paywall page: `{ "v": 1, "type": ..., "product_identifier"?, "url"? }`.
class BridgeMessage {
  const BridgeMessage(this.type, {this.productIdentifier, this.url, this.closeButton, this.gated});

  final String type;
  final String? productIdentifier;
  final String? url;
  final bool? closeButton;
  final bool? gated;

  static const types = {'ready', 'purchase', 'restore', 'close', 'open_url'};

  static BridgeMessage? parse(String raw) {
    try {
      final j = jsonDecode(raw);
      if (j is! Map || j['v'] != 1) return null;
      final type = j['type'];
      if (type is! String || !types.contains(type)) return null;
      return BridgeMessage(
        type,
        productIdentifier: j['product_identifier'] is String ? j['product_identifier'] as String : null,
        url: j['url'] is String ? j['url'] as String : null,
        closeButton: j['close_button'] is bool ? j['close_button'] as bool : null,
        gated: j['gated'] is bool ? j['gated'] as bool : null,
      );
    } catch (_) {
      return null;
    }
  }
}
