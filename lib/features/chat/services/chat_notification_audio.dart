import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

import 'chat_sound_settings.dart';

/// Satu pemutar suara untuk notifikasi global dan tombol tes suara.
class ChatNotificationAudio {
  ChatNotificationAudio._();
  static AudioPlayer? _player;
  static bool _busy = false;

  static Future<void> play({required String source, bool force = false}) async {
    if (!force && !ChatSoundSettings.enabled.value) {
      debugPrint('[ChatAudio] Dilewati: suara OFF ($source)');
      return;
    }
    if (_busy) {
      debugPrint('[ChatAudio] Dilewati: audio masih diproses ($source)');
      return;
    }
    _busy = true;
    try {
      final player = _player ??= AudioPlayer();
      await player.setVolume(1.0);
      await player.stop();
      debugPrint('[ChatAudio] Mulai putar: $source');
      await player.play(AssetSource('audio/aqua_ping.wav'));
      debugPrint('[ChatAudio] Perintah putar berhasil: $source');
    } catch (error, stackTrace) {
      debugPrint('[ChatAudio] GAGAL: $source; $error');
      if (kDebugMode || kProfileMode) {
        debugPrintStack(stackTrace: stackTrace);
      }
    } finally {
      _busy = false;
    }
  }
}
