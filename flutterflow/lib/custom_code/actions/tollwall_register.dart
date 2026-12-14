// Automatic FlutterFlow imports
import '/backend/schema/structs/index.dart';
import '/flutter_flow/flutter_flow_theme.dart';
import '/flutter_flow/flutter_flow_util.dart';
import '/custom_code/actions/index.dart'; // Imports other custom actions
import '/flutter_flow/custom_functions.dart'; // Imports custom functions
import 'package:flutter/material.dart';
// Begin custom action code
// DO NOT REMOVE OR MODIFY THE CODE ABOVE!

import 'package:tollwall/tollwall.dart';

/// The gate for a paid feature. Shows the paywall when the placement's rules say so and returns
/// true when the feature may run: no paywall applied, the customer bought or restored, or they
/// closed a paywall that is not gated. Turn on "Include BuildContext" for this action.
Future<bool> tollwallRegister(BuildContext context, String placement) async {
  final result = await Tollwall.register(context, placement);
  return result.featureRan;
}
