import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

/// Presence sebagai koneksi khusus ruang Chat. Jika tidak tersedia, tampil
/// status "tidak diketahui", bukan menyimpulkan semua orang offline.
class ChatPresenceReverbService {
  ChatPresenceReverbService({required this.apiBaseUrl, required this.wsBaseUrl,
    required this.appKey, required this.authToken});
  final String apiBaseUrl;
  final String wsBaseUrl;
  final String appKey;
  final String authToken;
  final Map<int, String> onlineUsers = {};
  final StreamController<Map<int, String>> _changes = StreamController.broadcast();
  Stream<Map<int, String>> get changes => _changes.stream;
  WebSocket? _socket;
  StreamSubscription<dynamic>? _subscription;
  bool _disposed = false;
  bool isConnected = false;
  // Bedakan socket hidup namun subscription belum siap dengan socket mati.
  bool get isSocketAlive => !_disposed && _socket != null;
  static const _channel = 'presence-chat-presence';
  Map<String, dynamic> _map(Object? raw) {
    if (raw is String) {
      try { return _map(jsonDecode(raw)); } catch (_) { return {}; }
    }
    return raw is Map ? Map<String, dynamic>.from(raw) : {};
  }
  void _emit() {
    if (!_disposed && !_changes.isClosed) _changes.add(Map.of(onlineUsers));
  }
  Future<void> connect() async {
    if (_disposed || _socket != null) return;
    final base = Uri.parse(wsBaseUrl);
    if (base.scheme != 'ws' && base.scheme != 'wss') return;
    final url = base.replace(path: '${base.path.replaceAll(RegExp(r'/+$'), '')}/app/${Uri.encodeComponent(appKey)}',
      queryParameters: {'protocol':'7', 'client':'flutter', 'version':'1.0', 'flash':'false'});
    debugPrint('[ChatPresence] Menghubungkan ke server');
    final socket = await WebSocket.connect(url.toString()).timeout(const Duration(seconds: 12));
    if (_disposed) { await socket.close(); return; }
    _socket = socket;
    socket.pingInterval = const Duration(seconds: 25);
    _subscription = socket.listen((raw) async {
      if (_disposed || raw is! String) return;
      final frame = _map(raw);
      final event = frame['event']?.toString() ?? '';
      final data = _map(frame['data']);
      if (event == 'pusher:connection_established') {
        final id = data['socket_id']?.toString() ?? '';
        if (id.isEmpty) return;
        try {
          final root = apiBaseUrl.replaceAll(RegExp(r'/+$'), '').replaceFirst(RegExp(r'/api$'), '');
          final response = await Dio().post<dynamic>('$root/api/broadcasting/auth',
            data: {'socket_id':id, 'channel_name':_channel},
            options: Options(contentType: Headers.formUrlEncodedContentType,
              headers: {'Authorization':'Bearer $authToken', 'Accept':'application/json'}));
          if (_socket != socket || _disposed) return;
          final payload = _map(response.data);
          final auth = payload['auth']?.toString();
          if (auth == null || auth.isEmpty) {
            debugPrint('[ChatPresence] Token otorisasi kosong');
            return;
          }
          socket.add(jsonEncode({'event':'pusher:subscribe', 'data':{
            'channel':_channel, 'auth':auth,
            if (payload['channel_data'] != null) 'channel_data':payload['channel_data']
          }}));
        } catch (error) {
          debugPrint('[ChatPresence] Otorisasi gagal: $error');
        }
      } else if (event == 'pusher_internal:subscription_succeeded') {
        debugPrint('[ChatPresence] Subscription berhasil');
        isConnected = true;
        onlineUsers.clear();
        final presence = _map(data['presence']);
        final hash = _map(presence['hash']);
        hash.forEach((id, item) {
          final userId = int.tryParse(id);
          if (userId != null) onlineUsers[userId] = _map(item)['name']?.toString() ?? 'Pengguna';
        });
        _emit();
      } else if (event == 'pusher:error') {
        debugPrint('[ChatPresence] Error subscription: ${data['message'] ?? data['code'] ?? 'unknown'}');
        isConnected = false;
        onlineUsers.clear();
        _emit();
      } else if (event == 'pusher_internal:member_added') {
        final userId = int.tryParse('${data['user_id']}');
        if (userId != null) {
          onlineUsers[userId] = _map(data['user_info'])['name']?.toString() ?? 'Pengguna';
          _emit();
        }
      } else if (event == 'pusher_internal:member_removed') {
        final userId = int.tryParse('${data['user_id']}');
        if (userId != null) { onlineUsers.remove(userId); _emit(); }
      }
    }, onDone: _reset, onError: (_) => _reset(), cancelOnError: false);
  }
  void _reset() {
    debugPrint('[ChatPresence] Socket terputus');
    _socket = null;
    isConnected = false;
    onlineUsers.clear();
    _emit();
  }
  Future<void> dispose() async {
    _disposed = true;
    await _subscription?.cancel();
    await _socket?.close();
    _socket = null;
    await _changes.close();
  }
}
