// The hosted paywall in a WebView, the native test purchase sheet and the browser checkout.
import 'dart:async';
import 'dart:convert';

// material.dart moves to package:material_ui after Flutter 3.47; it stays here so 3.27+ (and FlutterFlow) work.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/config.dart';
import '../core/core.dart';

const _bgLight = Color(0xFFFFF9EC);
const _bgDark = Color(0xFF12101F);
const _fgLight = Color(0xFF17132B);
const _fgDark = Color(0xFFF4EFE3);
const _accent = Color(0xFFFF6B35);
const _ink = Color(0xFF17132B);
const _badge = Color(0xFFFFD23F);

bool _dark(BuildContext c) => MediaQuery.platformBrightnessOf(c) == Brightness.dark;

/// Opens [url] in an in-app browser tab (Custom Tab / SFSafariViewController), else externally.
Future<bool> openInBrowser(String url) async {
  final uri = Uri.parse(url);
  try {
    if (await launchUrl(uri, mode: LaunchMode.inAppBrowserView)) return true;
  } catch (_) {/* fall through */}
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

/// The purchase UI on top of any screen: the test sheet and the checkout browser.
class FlutterPurchaseUi implements PurchaseUi {
  FlutterPurchaseUi(this.context);
  final BuildContext context;

  @override
  Future<bool> confirmTestPurchase(ProductDef product) async {
    if (!context.mounted) return false;
    // A plain route instead of showModalBottomSheet: it needs no MaterialLocalizations, so it also
    // works in apps built on package:material_ui or WidgetsApp.
    final sheetBg = _dark(context) ? const Color(0xFF221E33) : Colors.white;
    final r = await Navigator.of(context, rootNavigator: true).push<bool>(PageRouteBuilder<bool>(
      opaque: false,
      barrierColor: const Color(0x8A000000),
      barrierDismissible: true,
      barrierLabel: 'Close',
      settings: const RouteSettings(name: 'tollwall_test_purchase'),
      pageBuilder: (c, _, __) => Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Material(
            color: sheetBg,
            shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
            clipBehavior: Clip.antiAlias,
            child: TestPurchaseSheet(product: product),
          ),
        ),
      ),
      transitionsBuilder: (_, a, __, child) => SlideTransition(
        position: Tween(begin: const Offset(0, 1), end: Offset.zero).chain(CurveTween(curve: Curves.easeOutCubic)).animate(a),
        child: child,
      ),
    ));
    return r == true;
  }

  @override
  Future<bool> openCheckout(String url) => openInBrowser(url);
}

/// "Test purchase": clearly labeled TEST, no real charge.
class TestPurchaseSheet extends StatelessWidget {
  const TestPurchaseSheet({super.key, required this.product});
  final ProductDef product;

  @override
  Widget build(BuildContext context) {
    final fg = _dark(context) ? _fgDark : _fgLight;
    final muted = fg.withValues(alpha: 0.7);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text('Test purchase', style: TextStyle(color: fg, fontSize: 20, fontWeight: FontWeight.w700))),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(color: _badge, borderRadius: BorderRadius.circular(999)),
              child: const Text('TEST', style: TextStyle(color: _ink, fontWeight: FontWeight.w800, letterSpacing: 1.2, fontSize: 12)),
            ),
          ]),
          const SizedBox(height: 16),
          Text(product.name, style: TextStyle(color: fg, fontSize: 17, fontWeight: FontWeight.w600)),
          if ((product.pricePeriod ?? product.priceFormatted) != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(product.pricePeriod ?? product.priceFormatted!, style: TextStyle(color: muted, fontSize: 15)),
            ),
          const SizedBox(height: 12),
          Text('This is the TollWall test store. No real charge is made.', style: TextStyle(color: muted, fontSize: 14)),
          const SizedBox(height: 20),
          FilledButton(
            key: const Key('tollwall_test_simulate'),
            style: FilledButton.styleFrom(
              backgroundColor: _accent,
              foregroundColor: _ink,
              minimumSize: const Size.fromHeight(52),
              shape: const StadiumBorder(),
              textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Simulate purchase'),
          ),
          const SizedBox(height: 8),
          TextButton(
            key: const Key('tollwall_test_cancel'),
            style: TextButton.styleFrom(foregroundColor: fg, minimumSize: const Size.fromHeight(48)),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
        ]),
      ),
    );
  }
}

/// Full-screen hosted paywall. Pops with the [PaywallSession]'s result.
class PaywallPage extends StatefulWidget {
  const PaywallPage({super.key, required this.session, required this.paywallHost});
  final PaywallSession session;
  final String paywallHost;

  @override
  State<PaywallPage> createState() => _PaywallPageState();
}

class _PaywallPageState extends State<PaywallPage> {
  late final WebViewController _web;
  bool _loading = true;
  bool _failed = false;
  bool _closing = false;

  PaywallSession get _s => widget.session;

  @override
  void initState() {
    super.initState();
    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel('TollwallAndroid', onMessageReceived: (m) => _onMessage(m.message))
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (r) {
          if (PaywallUrls.isOnHost(r.url, widget.paywallHost)) return NavigationDecision.navigate;
          if (PaywallUrls.isHttps(r.url)) unawaited(openInBrowser(r.url));
          return NavigationDecision.prevent;
        },
        onPageFinished: (_) {
          if (mounted && !_failed) setState(() => _loading = false);
        },
        onWebResourceError: (e) {
          if (e.isForMainFrame ?? true) _fail();
        },
        onHttpError: (e) {
          final code = e.response?.statusCode ?? 0;
          if (code >= 400 && (e.request?.uri.toString().split('?').first == _s.url.split('?').first)) _fail();
        },
      ));
    _s.sendState = (state) {
      if (mounted) unawaited(_web.runJavaScript('window.tollwall&&window.tollwall.receive(${jsonEncode(jsonEncode(state))});').catchError((Object _) {}));
    };
    _s.ui = FlutterPurchaseUi(context);
    unawaited(_s.done.then((r) {
      if (mounted && !_closing) {
        _closing = true;
        Navigator.of(context).pop(r);
      }
    }));
    unawaited(_web.loadRequest(Uri.parse(_s.url)));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    unawaited(_web.setBackgroundColor(_dark(context) ? _bgDark : _bgLight));
  }

  void _fail() {
    if (mounted) {
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  void _retry() {
    setState(() {
      _failed = false;
      _loading = true;
    });
    unawaited(_web.loadRequest(Uri.parse(_s.url)));
  }

  void _onMessage(String raw) {
    final m = BridgeMessage.parse(raw);
    if (m == null) return;
    if (m.type == 'open_url') {
      if (PaywallUrls.isHttps(m.url)) unawaited(openInBrowser(m.url!));
      return;
    }
    if (m.type == 'ready' && mounted) setState(() => _loading = false);
    unawaited(_s.onMessage(m));
  }

  @override
  Widget build(BuildContext context) {
    final dark = _dark(context);
    final bg = dark ? _bgDark : _bgLight;
    final fg = dark ? _fgDark : _fgLight;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _s.dismiss();
      },
      child: Scaffold(
        backgroundColor: bg,
        body: SafeArea(
          child: Stack(children: [
            Positioned.fill(child: Offstage(offstage: _failed, child: WebViewWidget(controller: _web))),
            if (_loading && !_failed) Center(child: CircularProgressIndicator(color: _accent, semanticsLabel: 'Loading')),
            if (_failed)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text('This page could not be loaded', textAlign: TextAlign.center, style: TextStyle(color: fg, fontSize: 20, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    Text('Check your connection and try again.', textAlign: TextAlign.center, style: TextStyle(color: fg.withValues(alpha: 0.7))),
                    const SizedBox(height: 24),
                    FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: _accent, foregroundColor: _ink, shape: const StadiumBorder(), minimumSize: const Size(200, 48)),
                      onPressed: _retry,
                      child: const Text('Try again'),
                    ),
                    TextButton(style: TextButton.styleFrom(foregroundColor: fg), onPressed: _s.dismiss, child: const Text('Not now')),
                  ]),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}
