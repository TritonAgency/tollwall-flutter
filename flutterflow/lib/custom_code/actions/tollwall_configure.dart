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

// Your project's public key from the TollWall dashboard. A tw_pk_test_ key uses the built-in
// test store (no real charges); switch to the tw_pk_live_ key before you publish.
const _tollwallPublicKey = 'tw_pk_test_REPLACE_ME';

/// Sets TollWall up. Add it to main.dart's Initial Actions (no arguments needed there), or as
/// the first On Page Load action of your first page.
Future tollwallConfigure() async {
  await Tollwall.configure(_tollwallPublicKey);
}
