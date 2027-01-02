import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Sound and vibration for a new delivery offer while the app is open.
/// Alerts while the phone is locked or the app is closed need push
/// notifications, which come with the live (Supabase) version.
class OfferAlert {
  static AudioPlayer? _player;

  static Future<void> play() async {
    try {
      final player = _player ??= AudioPlayer();
      await player.stop();
      await player.play(AssetSource('sounds/offer_alert.wav'));
    } catch (e) {
      debugPrint('Offer sound could not play: $e');
    }
    for (var i = 0; i < 3; i++) {
      try {
        await HapticFeedback.vibrate();
      } catch (_) { /* Vibration is not available on every device. */ }
      await Future<void>.delayed(const Duration(milliseconds: 450));
    }
  }
}
