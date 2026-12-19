import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:dio/dio.dart';

import '../../../core/network/api_client.dart';

import '../../../core/constants/api_config.dart';
import '../pages/chat_inbox_refresh_bus.dart';
import '../pages/chat_inbox_reverb_service.dart';
import 'chat_sound_settings.dart';
import 'chat_notification_audio.dart';

/// Satu koneksi inbox untuk seluruh halaman dalam satu sesi login.
class ChatGlobalInbox extends StatefulWidget {
  const ChatGlobalInbox({super.key, required this.userId, required this.child});
  final int userId;
  final Widget child;

  @override
  State<ChatGlobalInbox> createState() => _ChatGlobalInboxState();
}

class _ChatGlobalInboxState extends State<ChatGlobalInbox>
    with WidgetsBindingObserver {
  static const _storage = FlutterSecureStorage();
  static const _appKey = String.fromEnvironment('REVERB_APP_KEY');
  static const _wsOverride = String.fromEnvironment('REVERB_WS_URL');
  ChatInboxReverbService? _service;
  StreamSubscription<Map<String, dynamic>>? _events;
  StreamSubscription<String>? _statuses;
  Timer? _retry;
  Timer? _refreshDelay;
  Timer? _fallbackPoll;
  bool _pollInFlight = false;
  bool _inboxConnected = false;
  bool _accessRejected = false;
  int? _previousUnread;
  DateTime? _lastRealtimeSound;
  bool _foreground = true;
  bool _connecting = false;
  int _connectionVersion = 0;
  final Set<int> _notified = <int>{};
  final List<int> _notificationOrder = <int>[];

  String get _apiRoot {
    final base = ApiConfig.baseUrl.replaceAll(RegExp(r'/+$'), '');
    return base.endsWith('/api') ? base.substring(0, base.length - 4) : base;
  }

  String get _wsUrl {
    if (_wsOverride.isNotEmpty) return _wsOverride;
    final api = Uri.parse(_apiRoot);
    return Uri(scheme: api.scheme == 'https' ? 'wss' : 'ws',
      host: api.host, port: 8080).toString().replaceAll(RegExp(r'/+$'), '');
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    debugPrint('[ChatGlobalInbox] Aktif untuk user_id=${widget.userId}');
    ChatSoundSettings.load();
    _startFallbackPolling();
    _connect();
  }

  @override
  void didUpdateWidget(covariant ChatGlobalInbox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.userId != oldWidget.userId) {
      _notified.clear();
      _notificationOrder.clear();
      _previousUnread = null;
      _accessRejected = false;
      _disconnect().then((_) {
        if (mounted && _foreground) _connect();
      });
    }
  }

  void _notifyRefresh() {
    _refreshDelay?.cancel();
    _refreshDelay = Timer(const Duration(milliseconds: 350), () {
      if (mounted && _foreground) ChatInboxRefreshBus.notify();
    });
  }

  void _startFallbackPolling() {
    _fallbackPoll?.cancel();
    if (!mounted || !_foreground || _accessRejected) return;
    // Reverb aktif: polling cukup sekali per menit; saat terputus: 15 detik.
    final interval = _inboxConnected ? const Duration(seconds: 60) :
        const Duration(seconds: 15);
    _fallbackPoll = Timer.periodic(interval, (_) => _pollUnread());
    _pollUnread(); // Baseline pertama tidak memicu suara notifikasi lama.
  }

  Future<void> _pollUnread() async {
    if (!mounted || !_foreground || _accessRejected || _pollInFlight) return;
    _pollInFlight = true;
    try {
      final token = await _storage.read(key: 'auth_token');
      if (!mounted || !_foreground || token == null || token.isEmpty) return;
      final response = await ApiClient.dio.get<dynamic>(
        '/chat-klarifikasi-packing',
        queryParameters: {'page': 1, 'per_page': 1},
        options: Options(headers: {
          'Authorization': 'Bearer $token',
          'Accept': 'application/json',
        }),
      );
      if (!mounted || !_foreground || response.data is! Map) return;
      final body = response.data as Map;
      final unread = int.tryParse('${body['jumlah_belum_dibaca_total']}');
      if (unread == null) return;
      final previous = _previousUnread;
      _previousUnread = unread;
      if (previous == null) {
        debugPrint('[ChatGlobalInbox] Baseline unread=$unread');
      }
      if (previous != null && unread != previous) {
        ChatInboxRefreshBus.notify();
      }
      if (previous != null && unread > previous &&
          (_lastRealtimeSound == null ||
           DateTime.now().difference(_lastRealtimeSound!) >
               const Duration(seconds: 20))) {
        debugPrint('[ChatGlobalInbox] Unread bertambah: $previous -> $unread (fallback)');
        _playNotificationSound(source: 'fallback');
      }
    } catch (error) {
      if (error is DioException &&
          (error.response?.statusCode == 401 || error.response?.statusCode == 403)) {
        _accessRejected = true;
        _fallbackPoll?.cancel();
        _fallbackPoll = null;
        _retry?.cancel();
        debugPrint('[ChatGlobalInbox] Inbox ditolak server; koneksi dihentikan.');
        await _disconnect();
      } else if (kDebugMode || kProfileMode) {
        debugPrint('[ChatGlobalInbox] Polling cadangan gagal: $error');
      }
    } finally {
      _pollInFlight = false;
    }
  }

  void _playNotificationSound({required String source}) {
    if (!ChatSoundSettings.enabled.value) {
      debugPrint('[ChatGlobalInbox] Suara OFF ($source)');
      return;
    }
    debugPrint('[ChatGlobalInbox] Meminta audio ($source)');
    ChatNotificationAudio.play(source: source);
  }

  void _onEvent(Map<String, dynamic> payload) {
    if (!mounted || !_foreground) return;
    final event = payload['_event']?.toString();
    debugPrint('[ChatGlobalInbox] Event inbox: $event');
    _notifyRefresh();
    if (event != 'chat.notifikasi.baru') return;
    final id = int.tryParse('${payload['pesan_id']}');
    if (id == null || id <= 0 || !_notified.add(id)) return;
    _notificationOrder.add(id);
    if (_notificationOrder.length > 300) {
      _notified.remove(_notificationOrder.removeAt(0));
    }
    // Suara hanya sekali per pesan, bukan ketika badge berubah/mention masuk.
    _lastRealtimeSound = DateTime.now();
    _playNotificationSound(source: 'reverb');
  }

  Future<void> _connect() async {
    if (!mounted || !_foreground || _connecting || _accessRejected) return;
    if (_appKey.isEmpty) {
      debugPrint('[ChatGlobalInbox] REVERB_APP_KEY kosong. Listener global tidak aktif.');
      return;
    }
    final version = ++_connectionVersion;
    _connecting = true;
    try {
      final token = await _storage.read(key: 'auth_token');
      if (!mounted || !_foreground || version != _connectionVersion ||
          token == null || token.isEmpty) {
        return;
      }
      await _events?.cancel();
      await _statuses?.cancel();
      await _service?.dispose();
      if (!mounted || !_foreground || version != _connectionVersion) return;
      final service = ChatInboxReverbService(
        apiBaseUrl: _apiRoot, wsBaseUrl: _wsUrl,
        appKey: _appKey, authToken: token, userId: widget.userId,
      );
      _service = service;
      _events = service.messages.listen(_onEvent);
      _statuses = service.statuses.listen((status) {
        if (!mounted || version != _connectionVersion) return;
        debugPrint('[ChatGlobalInbox] Status inbox Reverb: $status');
        if (status == 'terhubung') {
          _retry?.cancel();
          _inboxConnected = true;
          _startFallbackPolling(); // Segera sinkron setelah reconnect.
          ChatInboxRefreshBus.notify();
        } else if (status == 'terputus' || status.startsWith('error') ||
            status.startsWith('gagal')) {
          _inboxConnected = false;
          _startFallbackPolling();
          _scheduleRetry();
        }
      });
      await service.connect();
    } catch (error) {
      if (kDebugMode || kProfileMode) {
        debugPrint('[ChatGlobalInbox] Koneksi gagal: $error');
      }
      if (mounted && version == _connectionVersion) _scheduleRetry();
    } finally {
      _connecting = false;
      // Jika koneksi sebelumnya berakhir ketika proses masih berlangsung,
      // jangan biarkan scope diam tanpa koneksi hingga pengguna pindah halaman.
      if (mounted && _foreground && version != _connectionVersion &&
          _service == null && _retry == null) {
        _scheduleRetry();
      }
    }
  }

  void _scheduleRetry() {
    if (!mounted || !_foreground || _accessRejected) return;
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 8), () async {
      await _disconnect();
      if (mounted && _foreground) _connect();
    });
  }

  Future<void> _disconnect() async {
    ++_connectionVersion;
    _inboxConnected = false;
    _retry?.cancel();
    _retry = null;
    _refreshDelay?.cancel();
    await _events?.cancel();
    await _statuses?.cancel();
    _events = null;
    _statuses = null;
    final old = _service;
    _service = null;
    await old?.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (foreground == _foreground) return;
    _foreground = foreground;
    if (foreground && !_accessRejected) {
      _inboxConnected = false;
      _startFallbackPolling();
      _disconnect().then((_) { if (mounted && _foreground) _connect(); });
    } else {
      _fallbackPoll?.cancel();
      _fallbackPoll = null;
      _disconnect();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _foreground = false;
    _fallbackPoll?.cancel();
    _disconnect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
