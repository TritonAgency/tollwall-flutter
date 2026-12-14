// Mimics the main.dart FlutterFlow generates: Initial Actions run before runApp, and a page calls
// the other actions from its action flows.
import 'package:flutter/material.dart';

import 'custom_code/actions/index.dart' as actions;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await actions.tollwallConfigure();
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) => const MaterialApp(home: HomePageWidget());
}

class HomePageWidget extends StatefulWidget {
  const HomePageWidget({super.key});
  @override
  State<HomePageWidget> createState() => _HomePageWidgetState();
}

class _HomePageWidgetState extends State<HomePageWidget> {
  bool? isPro;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Column(children: [
          ElevatedButton(
            onPressed: () async {
              final allowed = await actions.tollwallRegister(context, 'export_pdf');
              if (allowed) {
                // ...the paid feature's actions...
              }
            },
            child: const Text('Export PDF'),
          ),
          ElevatedButton(
            onPressed: () async {
              isPro = await actions.tollwallHasEntitlement('pro');
              await actions.tollwallRestore();
              await actions.tollwallIdentify('firebase-uid-123');
              await actions.tollwallManageSubscription();
              setState(() {});
            },
            child: const Text('Account'),
          ),
        ]),
      );
}
