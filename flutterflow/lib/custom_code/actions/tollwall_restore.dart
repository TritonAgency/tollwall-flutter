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

/// Restores purchases (for a "Restore purchases" button). True when anything is active afterwards.
Future<bool> tollwallRestore() async {
  try {
    final info = await Tollwall.restore();
    return info.activeEntitlements.isNotEmpty;
  } catch (_) {
    return false;
  }
}
