import 'package:flutter/foundation.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'daily_session_service.dart';
import '../../../core/network/api_client.dart';

class AuthService {
  final Dio _dio = ApiClient.dio;

  final FlutterSecureStorage _storage =
      const FlutterSecureStorage();

  // LOGIN
  Future<Map<String, dynamic>> login({
    required String username,
    required String password,
  }) async {
    try {
      final response = await _dio.post(
        '/login',
        data: {
          'name': username,
          'password': password,
        },
      );

      return Map<String, dynamic>.from(
        response.data as Map,
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        throw Exception('Username atau password salah.');
      }

      if (e.response?.statusCode == 422) {
        throw Exception(
          'Username atau password tidak valid.',
        );
      }

      throw Exception(_networkError(e));
    }
  }

  Future<Map<String, dynamic>?> checkToken() async {
    final totalTimer = Stopwatch()..start();
    final stepTimer = Stopwatch()..start();
    // Hanya catat durasi dan status; jangan mencetak token atau identitas pengguna.
    final token = await _storage.read(key: 'auth_token');
    debugPrint('[AuthTiming] Baca token: ${stepTimer.elapsedMilliseconds} ms');
    if (token == null || token.isEmpty) {
      debugPrint('[AuthTiming] Sesi kosong; total: ${totalTimer.elapsedMilliseconds} ms');
      return null;
    }

    stepTimer.reset();
    final expired = await DailySessionService.isExpired(hasToken: true);
    debugPrint('[AuthTiming] Cek tanggal sesi: ${stepTimer.elapsedMilliseconds} ms');
    if (expired) {
      stepTimer.reset();
      await clearSession();
      debugPrint('[AuthTiming] Bersihkan sesi kedaluwarsa: ${stepTimer.elapsedMilliseconds} ms');
      debugPrint('[AuthTiming] Total pemeriksaan: ${totalTimer.elapsedMilliseconds} ms');
      return null;
    }

    try {
      stepTimer.reset();
      final response = await _dio.get(
        '/me',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      debugPrint('[AuthTiming] Request /me: ${stepTimer.elapsedMilliseconds} ms');
      debugPrint('[AuthTiming] Total pemeriksaan: ${totalTimer.elapsedMilliseconds} ms');
      return Map<String, dynamic>.from(response.data as Map);
    } on DioException catch (e) {
      debugPrint('[AuthTiming] Request /me gagal setelah ${stepTimer.elapsedMilliseconds} ms; status=${e.response?.statusCode ?? 'network'}');
      if (e.response?.statusCode == 401) {
        await clearSession();
        debugPrint('[AuthTiming] Sesi tidak valid; total: ${totalTimer.elapsedMilliseconds} ms');
        return null;
      }
      // Jangan hapus sesi jika hanya internet atau server bermasalah.
      throw Exception(_networkError(e));
    }
  }

  Future<void> logout() async {
    final token = await _storage.read(
      key: 'auth_token',
    );

    if (token == null || token.isEmpty) {
      await clearSession();
      return;
    }

    try {
      await _dio.post(
        '/logout',
        options: Options(
          headers: {
            'Authorization': 'Bearer $token',
          },
        ),
      );

      await clearSession();
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        // Token sudah tidak valid di server.
        await clearSession();
        return;
      }

      throw Exception(_networkError(e));
    }
  }

  // HAPUS DATA SESI LOKAL
  Future<void> clearSession() async {
    for (final key in [
      'auth_token',
      'user_id',
      'username',
      'user_role',
      'user_leader',
      'user_platform',
      'session_login_date_wib',
    ]) {
      await _storage.delete(key: key);
    }
  }

  String _networkError(DioException e) {
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.connectionError) {
      return 'Tidak dapat terhubung ke server Laravel.';
    }

    if (e.response?.statusCode == 500) {
      return 'Terjadi gangguan pada server Laravel.';
    }

    return 'Request API gagal. '
        'Status: ${e.response?.statusCode ?? "Tidak diketahui"}';
  }
}
