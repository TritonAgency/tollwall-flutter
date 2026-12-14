import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:tollwall/tollwall.dart';

// Your project's public TEST key (built-in test store, no real charges), passed at build time:
//   flutter run --dart-define=TOLLWALL_KEY=tw_pk_test_...
// Without it the app runs on a placeholder: the SDK fails open and the paywall cannot load.
const tollwallKey = String.fromEnvironment('TOLLWALL_KEY', defaultValue: 'tw_pk_test_REPLACE_ME');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Tollwall.configure(tollwallKey, options: const TollwallOptions(logLevel: TollwallLogLevel.info));
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'TollWall Flutter',
        theme: ThemeData(colorSchemeSeed: const Color(0xFFFF6B35)),
        darkTheme: ThemeData(colorSchemeSeed: const Color(0xFFFF6B35), brightness: Brightness.dark),
        home: const HomePage(),
      );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String _log = 'Tap a button.';
  late final StreamSubscription<CustomerInfo?> _sub;

  @override
  void initState() {
    super.initState();
    _sub = Tollwall.customerInfoStream.listen((_) => setState(() {}));
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }

  void _say(String s) => setState(() => _log = s);

  Future<void> _premium() async {
    final r = await Tollwall.register(context, 'premium_feature', onFeature: () => _say('Premium feature ran.'));
    if (!r.featureRan) _say('Not unlocked (${r.outcome.name}).');
  }

  Future<void> _restore() async {
    try {
      final info = await Tollwall.restore();
      _say('Restored: ${info.activeEntitlements.isEmpty ? 'nothing active' : info.activeEntitlements.join(', ')}');
    } on TollwallException catch (e) {
      _say('Restore failed: ${e.code}');
    }
  }

  Future<void> _manage() async {
    try {
      await Tollwall.openManageSubscriptions();
    } on TollwallException catch (e) {
      _say('Manage failed: ${e.code}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final pro = Tollwall.hasEntitlement('pro');
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('TollWall Flutter example')),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        Card(
          child: ListTile(
            key: const Key('status'),
            leading: Icon(pro ? Icons.verified : Icons.lock_outline),
            title: Text(pro ? 'Pro: active' : 'Free plan', style: t.titleMedium),
            subtitle: Text(Tollwall.isConfigured ? Tollwall.appUserId : 'not configured', maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(key: const Key('premium'), onPressed: _premium, icon: const Icon(Icons.star), label: const Text('Premium feature')),
        const SizedBox(height: 8),
        OutlinedButton(onPressed: _restore, child: const Text('Restore purchases')),
        OutlinedButton(onPressed: _manage, child: const Text('Manage subscription')),
        OutlinedButton(
          onPressed: () async {
            await Tollwall.reset();
            _say('Signed out: new anonymous customer.');
          },
          child: const Text('Reset (sign out)'),
        ),
        const SizedBox(height: 16),
        Text(_log, key: const Key('log'), style: t.bodyLarge),
      ]),
    );
  }
}
