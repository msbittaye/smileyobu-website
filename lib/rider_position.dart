import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'i18n/material.dart';

/// The position of a rider who is online. It keeps running while Google Maps is open or the screen is off:
/// Android shows the notification "You are online" for it, the iPhone a blue sign at the top.
class RiderPosition {
  static const _explainedKey = 'smileyobu_rider_position_explained';

  static LocationSettings get _settings => switch (defaultTargetPlatform) {
    TargetPlatform.android => AndroidSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 25,
      intervalDuration: const Duration(seconds: 10),
      foregroundNotificationConfig: ForegroundNotificationConfig(
        notificationTitle: tr('You are online'),
        notificationText: tr('SmileYobu shares your position until you go offline.'),
        notificationChannelName: tr('You are online'),
        enableWakeLock: true,
        setOngoing: true,
      ),
    ),
    TargetPlatform.iOS => AppleSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 25,
      activityType: ActivityType.otherNavigation,
      showBackgroundLocationIndicator: true,
      allowBackgroundLocationUpdates: true,
    ),
    _ => const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 25),
  };

  /// Everybody who listens gets the same stream; it ends when nobody listens any more.
  static Stream<Position> stream() => Geolocator.getPositionStream(locationSettings: _settings);

  /// Before the first time online on this phone: says clearly what is shared and until when.
  static Future<bool> explain(BuildContext context) async {
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_explainedKey) == true) return true;
    } catch (_) { /* Explained again next time. */ }
    if (!context.mounted) return false;
    final yes = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
      icon: const Icon(Icons.my_location, size: 40, color: Color(0xFF1656A0)),
      title: const Text('Your position while you are online', textAlign: TextAlign.center),
      content: const Text('While you are online, SmileYobu shares your position, also when you use another app such as '
          'Google Maps or the screen is off. This is how you get offers near you, and how your customer and Dispatch can follow the delivery.\n\n'
          'It stops when you go offline.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Not now')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('OK, go online')),
      ],
    ));
    if (yes != true) return false;
    try { await prefs?.setBool(_explainedKey, true); } catch (_) {}
    return true;
  }
}
