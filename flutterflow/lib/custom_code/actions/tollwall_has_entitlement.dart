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

/// True when the customer has the entitlement (for example "pro") right now. Asks TollWall when
/// the cached answer is older than 5 minutes; works offline from the cache.
Future<bool> tollwallHasEntitlement(String entitlement) async {
  try {
    await Tollwall.customerInfo();
  } catch (_) {
    // Offline: the cached answer below still counts.
  }
  return Tollwall.hasEntitlement(entitlement);
}
