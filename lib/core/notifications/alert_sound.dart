import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

/// Short chime for in-app admin alerts (e.g. "new order received").
///
/// One shared player, reused for every alert. On web, browsers only allow
/// audio after the user has interacted with the page. The admin has always
/// clicked through login before polling starts, so that's already satisfied.
class AlertSound {
  AlertSound._();

  static final AudioPlayer _player = AudioPlayer()..setReleaseMode(ReleaseMode.stop);

  static Future<void> playNewOrder() async {
    try {
      await _player.stop();
      await _player.play(AssetSource('sounds/new_order.wav'), volume: 1.0);
    } catch (e) {
      // A missing sound should never break the alert itself.
      debugPrint('[alert-sound] failed to play: $e');
    }
  }
}
