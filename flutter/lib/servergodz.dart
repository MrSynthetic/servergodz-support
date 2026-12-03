// ServerGodz Support: personal Android downloads carry the customer's one-time
// enrollment token in assets/sg_enroll.txt (written by servergodz.co.uk when the
// customer downloads). Hand it to the core, which links this phone to the
// customer's account on its next check-in with the dashboard.
import 'package:flutter/services.dart' show rootBundle;

import 'models/platform_model.dart';

final _token = RegExp(r'^[A-Z0-9]{16,64}$');

Future<void> servergodzLoadEnrollToken() async {
  try {
    final raw =
        (await rootBundle.loadString('assets/sg_enroll.txt')).trim().toUpperCase();
    if (!_token.hasMatch(raw)) return;
    final current = await bind.mainGetOption(key: 'sg-enroll-token');
    if (current != raw) {
      await bind.mainSetOption(key: 'sg-enroll-token', value: raw);
    }
  } catch (_) {
    // No personal token in this build: nothing to do.
  }
}
