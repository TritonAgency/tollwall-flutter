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

/// Optional: after sign-in, links the customer to your user id (purchases made before sign-in move
/// along). Use an id that cannot be guessed, such as the Firebase or Supabase user id.
Future tollwallIdentify(String userId) async {
  await Tollwall.identify(userId);
}
