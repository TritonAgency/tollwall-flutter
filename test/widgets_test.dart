// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tollwall/src/core/config.dart';
import 'package:tollwall/src/flutter/paywall_page.dart';
import 'package:tollwall/tollwall.dart';

void main() {
  // Apps on package:material_ui (or a bare WidgetsApp) have no MaterialLocalizations: the test
  // purchase sheet must still open. This crashed on the emulator before 0.1.0.
  testWidgets('test purchase sheet works without MaterialLocalizations', (t) async {
    bool? answer;
    await t.pumpWidget(WidgetsApp(
      color: const Color(0xFFFFFFFF),
      pageRouteBuilder: <T>(RouteSettings s, WidgetBuilder b) => PageRouteBuilder<T>(settings: s, pageBuilder: (c, _, __) => b(c)),
      home: Builder(
        builder: (c) => GestureDetector(
          onTap: () async => answer = await FlutterPurchaseUi(c).confirmTestPurchase(
              const ProductDef(identifier: 'pro_monthly', name: 'Pro monthly', type: 'subscription', pricePeriod: r'$2.99 / month')),
          child: const Text('buy', textDirection: TextDirection.ltr),
        ),
      ),
    ));
    await t.tap(find.text('buy'));
    await t.pumpAndSettle();
    expect(find.text('Test purchase'), findsOneWidget);
    expect(find.text('TEST'), findsOneWidget);
    expect(find.text(r'$2.99 / month'), findsOneWidget);
    await t.tap(find.byKey(const Key('tollwall_test_simulate')));
    await t.pumpAndSettle();
    expect(answer, isTrue);

    await t.tap(find.text('buy'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('tollwall_test_cancel')));
    await t.pumpAndSettle();
    expect(answer, isFalse);
  });

  testWidgets('register before configure fails open', (t) async {
    late RegisterResult r;
    var ran = false;
    await t.pumpWidget(Builder(builder: (c) {
      Tollwall.register(c, 'x', onFeature: () => ran = true).then((v) => r = v);
      return const SizedBox();
    }));
    await t.pump();
    expect(ran, isTrue);
    expect(r.outcome, RegisterOutcome.error);
    expect(Tollwall.hasEntitlement('pro'), isFalse);
  });
}
