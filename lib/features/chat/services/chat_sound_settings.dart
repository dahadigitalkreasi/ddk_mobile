import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Pengaturan suara bersama bagi halaman chat dan listener global.
class ChatSoundSettings {
  ChatSoundSettings._();
  static const _storage = FlutterSecureStorage();
  static const _key = 'chat_notification_sound_enabled';
  static final ValueNotifier<bool> enabled = ValueNotifier<bool>(true);
  static Future<void> load() async {
    try {
      enabled.value = (await _storage.read(key: _key)) != 'false';
    } catch (_) {
      enabled.value = true;
    }
  }
  static Future<void> setEnabled(bool next) async {
    enabled.value = next;
    await _storage.write(key: _key, value: next.toString());
  }
}
