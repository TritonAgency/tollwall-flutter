/// TollWall: paywalls, subscriptions and entitlements for Flutter and FlutterFlow apps.
///
/// ```dart
/// await Tollwall.configure('tw_pk_test_...');
/// await Tollwall.register(context, 'export_pdf', onFeature: exportPdf);
/// if (Tollwall.hasEntitlement('pro')) { ... }
/// ```
library;

export 'src/events.dart' show ClarityAdapter, TollwallAnalyticsEvent, TollwallEventListener;
export 'src/models.dart';
export 'src/options.dart';
export 'src/tollwall.dart' show Tollwall, TollwallProduct;
