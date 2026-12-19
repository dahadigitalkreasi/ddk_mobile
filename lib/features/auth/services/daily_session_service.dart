import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class DailySessionService {
  DailySessionService._();

  static const _storage = FlutterSecureStorage();
  static const sessionDateKey = 'session_login_date_wib';

  // WIB adalah UTC+7, tidak bergantung pada zona waktu HP.
  static String _todayWib() {
    final now = DateTime.now().toUtc().add(const Duration(hours: 7));
    String two(int value) => value.toString().padLeft(2, '0');
    return '${now.year}-${two(now.month)}-${two(now.day)}';
  }

  static Future<void> saveLoginDate() async {
    await _storage.write(key: sessionDateKey, value: _todayWib());
  }

  // Jika pemanggil sudah membaca token, hindari pembacaan kedua.
  // Default tetap aman untuk pemanggil lain (misalnya timer sesi harian).
  static Future<bool> isExpired({bool hasToken = false}) async {
    if (!hasToken) {
      final token = await _storage.read(key: 'auth_token');
      if (token == null || token.isEmpty) return false;
    }

    final loginDate = await _storage.read(key: sessionDateKey);
    // Session lama tanpa tanggal login wajib login ulang.
    return loginDate != _todayWib();
  }
}