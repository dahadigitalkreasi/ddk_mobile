import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/constants/api_config.dart';
import '../../../core/network/api_client.dart';
import '../services/chat_reverb_service.dart';
import '../services/chat_presence_reverb_service.dart';
import 'chat_order_preview_sheet.dart';

class ChatDetailPage extends StatefulWidget {
  const ChatDetailPage({super.key, required this.chatId});

  final int chatId;

  @override
  State<ChatDetailPage> createState() => _ChatDetailPageState();
}

class _ChatDetailPageState extends State<ChatDetailPage>
    with WidgetsBindingObserver {
  static const _storage = FlutterSecureStorage();
  static const _appKey = String.fromEnvironment('REVERB_APP_KEY');
  static const _wsOverride = String.fromEnvironment('REVERB_WS_URL');

  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _picker = ImagePicker();
  XFile? _selectedPhoto;
  Map<String, dynamic>? _replyTo;
  final Map<int, String> _selectedMentions = {};
  List<Map<String, dynamic>> _mentionSuggestions = [];
  Timer? _mentionTimer;
  int _mentionSequence = 0;
  String? _mentionQuery;
  final Map<int, Map<String, dynamic>> _byId = {};

  ChatReverbService? _reverb;
  StreamSubscription<Map<String, dynamic>>? _messageSub;
  StreamSubscription<Map<String, dynamic>>? _readReceiptSub;
  StreamSubscription<String>? _statusSub;
  StreamSubscription<Map<String, dynamic>>? _typingSub;
  StreamSubscription<Map<int, String>>? _presenceSub;
  ChatPresenceReverbService? _presence;
  final Map<int, String> _onlineUsers = {};
  final Map<int, DateTime> _typingUsers = {};
  final Map<int, String> _typingNames = {};
  bool _presenceReady = false;
  Timer? _typingExpiry;
  Timer? _typingStop;
  Timer? _typingHeartbeat;
  Timer? _presenceRecoveryTimer;
  bool _typingSent = false;
  Timer? _reconnectTimer;
  Timer? _fallbackTimer;
  bool _connectingRealtime = false;
  bool _appActive = true;
  int _retrySeconds = 5;
  String? _token;
  int? _myUserId;
  Map<String, dynamic>? _chat;
  String _realtimeStatus = 'belum terhubung';
  String? _error;
  bool _loading = true;
  bool _accessRevoked = false;
  bool _sessionExpired = false;
  bool _sending = false;
  bool _closing = false;
  bool _loadingOlder = false;
  bool _latestRequestRunning = false;
  bool _hasMore = false;
  bool _readRequestInFlight = false;
  int _lastReadAckId = 0;
  // Cursor baca per pengguna (event Reverb), tidak memodifikasi dibaca_at global.
  final Map<int, int> _readCursorByUser = {};
  Timer? _draftTimer;
  bool _restoringDraft = false;
  String? _draftKey;
  String? _pendingKey;
  String? _pendingMessageText;
  String? _pendingMessageId;
  String? _sendNotice;

  static String _uuidV4() {
    final values = List<int>.generate(16, (_) => Random.secure().nextInt(256));
    values[6] = (values[6] & 0x0f) | 0x40;
    values[8] = (values[8] & 0x3f) | 0x80;
    final hex = values
        .map((value) => value.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  Future<void> _restoreDraft(int userId) async {
    _draftKey = 'chat_draft_${userId}_${widget.chatId}';
    _pendingKey = 'chat_pending_${userId}_${widget.chatId}';
    final storedDraft = await _storage.read(key: _draftKey!);
    final storedPending = await _storage.read(key: _pendingKey!);
    if (!mounted) {
      return;
    }
    // Jangan menimpa ketikan pengguna yang dibuat saat membaca storage.
    if (_input.text.isEmpty && storedDraft != null && storedDraft.isNotEmpty) {
      _restoringDraft = true;
      _input.text = storedDraft;
      _input.selection = TextSelection.collapsed(offset: _input.text.length);
      _restoringDraft = false;
    }
    if (storedPending != null) {
      try {
        final pending = jsonDecode(storedPending);
        if (pending is Map &&
            pending['text'] is String &&
            pending['id'] is String) {
          _pendingMessageText = pending['text'] as String;
          _pendingMessageId = pending['id'] as String;
        }
      } catch (_) {
        // Data draft lama yang rusak tidak boleh menghambat Chat.
      }
    }
    if (mounted) setState(() {});
  }

  void _onDraftChanged() {
    if (_restoringDraft || _draftKey == null) return;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), () {
      final key = _draftKey;
      if (key == null) return;
      final draft = _input.text;
      if (draft.isEmpty) {
        _storage.delete(key: key);
      } else {
        _storage.write(key: key, value: draft);
      }
    });
    _refreshMentionAutocomplete();
    if (_sendNotice != null && mounted) setState(() => _sendNotice = null);
  }

  Future<String> _idForMessage(String signature) async {
    if (_pendingMessageText == signature && _pendingMessageId != null) {
      return _pendingMessageId!;
    }
    final id = _uuidV4();
    final key = _pendingKey;
    if (key == null) throw StateError('Penyimpanan chat belum siap.');
    await _storage.write(key: key, value: jsonEncode({'text': signature, 'id': id}));
    _pendingMessageText = signature;
    _pendingMessageId = id;
    return id;
  }

  Future<void> _clearDeliveredMessage() async {
    _draftTimer?.cancel();
    _restoringDraft = true;
    _input.clear();
    _restoringDraft = false;
    _pendingMessageText = null;
    _pendingMessageId = null;
    _selectedPhoto = null;
    _replyTo = null;
    _selectedMentions.clear();
    _mentionSuggestions = [];
    _mentionQuery = null;
    final draft = _draftKey;
    final pending = _pendingKey;
    if (draft != null) await _storage.delete(key: draft);
    if (pending != null) await _storage.delete(key: pending);
  }

  // Mention yang valid dikirim sebagai user_id, bukan hanya teks @nama.
  void _refreshMentionAutocomplete() {
    _mentionTimer?.cancel();
    final cursor = _input.selection.baseOffset;
    final before = _input.text.substring(0, cursor < 0 ? _input.text.length : cursor);
    final match = RegExp(r'(^|\s)@([^\s@]{0,40})$').firstMatch(before);
    final current = match?.group(2);
    if (current == null || _token == null) {
      ++_mentionSequence;
      if (_mentionQuery != null || _mentionSuggestions.isNotEmpty) {
        setState(() { _mentionQuery = null; _mentionSuggestions = []; });
      }
      return;
    }
    _mentionQuery = current;
    final sequence = ++_mentionSequence;
    _mentionTimer = Timer(const Duration(milliseconds: 300), () async {
      try {
        final result = await ApiClient.dio.get<dynamic>(
          '/chat-klarifikasi-packing/${widget.chatId}/mentionable-users',
          queryParameters: current.isEmpty ? null : {'search': current},
          options: _authOptions,
        );
        final data = _map(result.data)['data'];
        if (!mounted || sequence != _mentionSequence) return;
        setState(() => _mentionSuggestions = data is List
            ? data.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).take(8).toList()
            : []);
      } catch (_) {
        if (mounted && sequence == _mentionSequence) {
          setState(() => _mentionSuggestions = []);
        }
      }
    });
  }

  void _chooseMention(Map<String, dynamic> user) {
    final id = int.tryParse('${user['id']}');
    final name = user['name']?.toString().trim() ?? '';
    if (id == null || name.isEmpty) return;
    final cursor = _input.selection.baseOffset < 0
        ? _input.text.length : _input.selection.baseOffset;
    final prefix = _input.text.substring(0, cursor);
    final match = RegExp(r'(^|\s)@([^\s@]{0,40})$').firstMatch(prefix);
    if (match == null) return;
    final start = match.start + (match.group(1)?.length ?? 0);
    final next = '${_input.text.substring(0, start)}@$name '
        '${_input.text.substring(cursor)}';
    final newCursor = start + name.length + 2;
    _selectedMentions[id] = name;
    _input.value = TextEditingValue(text: next,
        selection: TextSelection.collapsed(offset: newCursor));
    setState(() { _mentionSuggestions = []; _mentionQuery = null; });
    ++_mentionSequence;
  }

  List<int> get _activeMentionIds => _selectedMentions.entries
      .where((e) => _input.text.contains('@${e.value}'))
      .map((e) => e.key).take(20).toList();

  Future<void> _pickChatPhoto() async {
    try {
      final file = await _picker.pickImage(source: ImageSource.gallery,
          imageQuality: 85);
      if (file == null || !mounted) return;
      final extension = file.name.split('.').last.toLowerCase();
      if (!['jpg', 'jpeg', 'png', 'webp', 'gif'].contains(extension)) {
        _showChatError('Foto harus JPG, PNG, WEBP, atau GIF.');
        return;
      }
      if (await File(file.path).length() > 10 * 1024 * 1024) {
        _showChatError('Ukuran foto maksimal 10 MB.');
        return;
      }
      setState(() => _selectedPhoto = file);
    } catch (error) {
      _showChatError('Gagal memilih foto: $error');
    }
  }

  void _showChatError(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Uri? _mediaUri(Map<String, dynamic> message) {
    // Jangan mengirim Authorization ke URL dari payload yang tidak dipercaya.
    // Selalu bentuk endpoint media privat dari API_BASE_URL dan ID pesan.
    final id = _id(message);
    if (id <= 0 || (message['media_name'] == null &&
        message['media_api_url'] == null)) {
      return null;
    }
    return Uri.parse('$_apiRoot/api/chat-klarifikasi-packing/media/$id');
  }

  void _previewMedia(Uri uri) {
    showDialog<void>(context: context, builder: (ctx) => Dialog(
      child: Stack(children: [
        InteractiveViewer(child: Image.network(uri.toString(),
          headers: {'Authorization': 'Bearer $_token'},
          errorBuilder: (context, error, stackTrace) => const Padding(
            padding: EdgeInsets.all(24), child: Text('Foto gagal dibuka.')))),
        Positioned(top: 0, right: 0, child: IconButton(
          tooltip: 'Tutup', onPressed: () => Navigator.pop(ctx),
          icon: const Icon(Icons.close))),
      ]),
    ));
  }

  Widget _replyPreview(Map<String, dynamic> original, {bool composer = false}) {
    final sender = _map(original['pengirim']);
    final name = sender['name']?.toString() ??
        original['pengirim_nama']?.toString() ?? 'Pengguna';
    final text = original['pesan']?.toString().trim() ?? '';
    final photo = original['media_name'] != null;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: const BoxDecoration(border: Border(
        left: BorderSide(color: Colors.blue, width: 3))),
      child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(name, style: const TextStyle(fontWeight: FontWeight.w600,
                fontSize: 11)),
            Text(text.isNotEmpty ? text : (photo ? 'Foto' : 'Pesan'),
              maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12)),
          ])),
        if (composer) IconButton(
          tooltip: 'Batalkan balasan', icon: const Icon(Icons.close, size: 18),
          onPressed: () => setState(() => _replyTo = null)),
      ]),
    );
  }

  List<Map<String, dynamic>> get _messages {
    final values = _byId.values.toList();
    values.sort((a, b) => _id(a).compareTo(_id(b)));
    return values;
  }

  static int _id(Map<String, dynamic> data) =>
      int.tryParse(data['id'].toString()) ?? 0;

  static Map<String, dynamic> _map(Object? raw) =>
      raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};

  /// Hentikan akses klien pada respons penolakan server, bukan hanya error UI.
  bool _isAccessError(Object error) => error is DioException &&
      (error.response?.statusCode == 401 || error.response?.statusCode == 403);

  Future<void> _revokeChatAccess(Object error) async {
    if (_accessRevoked || !mounted) return;
    final unauthorized = error is DioException && error.response?.statusCode == 401;
    _accessRevoked = true;
    _sessionExpired = unauthorized;
    _reconnectTimer?.cancel();
    _fallbackTimer?.cancel();
    _presenceRecoveryTimer?.cancel();
    _typingStop?.cancel();
    _typingHeartbeat?.cancel();
    _mentionTimer?.cancel();
    ++_mentionSequence;
    _typingSent = false;
    _token = null; // Cegah request chat baru; token login utama ditangani AuthGate.
    if (mounted) {
      setState(() {
        _byId.clear();
        _chat = null;
        _selectedPhoto = null;
        _replyTo = null;
        _selectedMentions.clear();
        _mentionSuggestions.clear();
        _typingUsers.clear();
        _typingNames.clear();
        _onlineUsers.clear();
        _presenceReady = false;
        _input.clear();
        _loading = false;
        _error = unauthorized
            ? 'Sesi telah berakhir. Silakan masuk kembali.'
            : 'Akses Chat Klarifikasi tidak diizinkan untuk akun ini.';
      });
    }
    // Hindari mempertahankan draft/pesan yang tidak lagi boleh diakses.
    final draftKey = _draftKey;
    final pendingKey = _pendingKey;
    _draftKey = null;
    _pendingKey = null;
    if (draftKey != null) await _storage.delete(key: draftKey);
    if (pendingKey != null) await _storage.delete(key: pendingKey);
    await _messageSub?.cancel();
    await _readReceiptSub?.cancel();
    await _typingSub?.cancel();
    await _statusSub?.cancel();
    await _reverb?.dispose();
    await _disposePresence();
    _reverb = null;
  }

  static String _readError(Object error) {
    if (error is DioException) {
      final body = _map(error.response?.data);
      return body['message']?.toString() ??
          'Request gagal (HTTP ${error.response?.statusCode ?? '-'}).';
    }
    return error.toString().replaceFirst('Exception: ', '');
  }

  String get _apiRoot {
    final base = ApiConfig.baseUrl.replaceAll(RegExp(r'/$'), '');
    return base.endsWith('/api') ? base.substring(0, base.length - 4) : base;
  }

  String get _wsUrl {
    if (_wsOverride.isNotEmpty) return _wsOverride;
    final api = Uri.parse(_apiRoot);
    // Port 8080 adalah port Reverb default untuk pengujian lokal.
    // Pada hosting gunakan --dart-define=REVERB_WS_URL=wss://...
    return Uri(
      scheme: api.scheme == 'https' ? 'wss' : 'ws',
      host: api.host,
      port: 8080,
    ).toString().replaceAll(RegExp(r'/$'), '');
  }

  Options get _authOptions => Options(
    headers: {'Authorization': 'Bearer $_token', 'Accept': 'application/json'},
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _input.addListener(_onDraftChanged);
    _input.addListener(_onTypingChanged);
    _typingExpiry = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _typingUsers.isEmpty) return;
      final now = DateTime.now();
      final old = _typingUsers.length;
      _typingUsers.removeWhere((_, stamp) => now.difference(stamp) > const Duration(seconds: 5));
      if (old != _typingUsers.length) setState(() {});
    });
    // Polling hanya sebagai jaring pengaman; Reverb tetap sumber utama realtime.
    // Interval lebih panjang ketika subscription sehat untuk menghemat request.
    _syncFallbackTimer();
    // Presence punya socket sendiri: pulihkan jika koneksinya terputus.
    _presenceRecoveryTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (!mounted || !_appActive || _token == null || _appKey.isEmpty) return;
      final service = _presence;
      if (service == null) {
        _startPresence();
      } else if (!service.isSocketAlive || !service.isConnected) {
        _disposePresence().then((_) {
          if (mounted && _appActive) _startPresence();
        });
      }
    });
    _initialize();
  }

  void _onTypingChanged() {
    if (_accessRevoked || !_appActive || _token == null || _sending || _appKey.isEmpty) return;
    if (_input.text.trim().isEmpty) {
      _stopTyping();
      return;
    }
    _typingStop?.cancel();
    _typingStop = Timer(const Duration(milliseconds: 2500), _stopTyping);
    if (!_typingSent) {
      _typingSent = true;
      _sendTyping(true);
      _typingHeartbeat?.cancel();
      _typingHeartbeat = Timer.periodic(const Duration(seconds: 2), (_) {
        if (_typingSent && _appActive) _sendTyping(true);
      });
    }
  }

  Future<void> _sendTyping(bool active) async {
    if (_accessRevoked || _token == null || !_appActive || _reverb?.isSubscribed != true) return;
    try {
      await ApiClient.dio.post<dynamic>(
        '/chat-klarifikasi-packing/${widget.chatId}/typing',
        data: {'typing': active}, options: _authOptions);
    } catch (_) { /* Indikator mengetik tidak boleh menghambat pesan. */ }
  }

  void _stopTyping() {
    _typingStop?.cancel();
    _typingHeartbeat?.cancel();
    if (!_typingSent) return;
    _typingSent = false;
    _sendTyping(false);
  }

  Future<void> _disposePresence() async {
    final service = _presence;
    _presence = null;
    await _presenceSub?.cancel();
    _presenceSub = null;
    await service?.dispose();
    if (mounted) {
      setState(() {
        _presenceReady = false;
        _onlineUsers.clear();
      });
    }
  }

  Future<void> _startPresence() async {
    if (_accessRevoked || !_appActive || _token == null || _appKey.isEmpty || _presence != null) return;
    final service = ChatPresenceReverbService(apiBaseUrl: _apiRoot,
      wsBaseUrl: _wsUrl, appKey: _appKey, authToken: _token!);
    _presence = service;
    _presenceSub = service.changes.listen((users) {
      if (mounted) {
        setState(() {
          _presenceReady = service.isConnected;
          _onlineUsers..clear()..addAll(users);
        });
      }
    });
    try { await service.connect(); } catch (_) {
      await _presenceSub?.cancel();
      await service.dispose();
      if (identical(_presence, service)) _presence = null;
    }
  }

  Future<void> _openOrderPreview() async {
    if (_accessRevoked) return;
    final number = _chat?['no_pesanan']?.toString().trim() ?? '';
    if (number.isEmpty) return;
    await showModalBottomSheet<void>(context: context, isScrollControlled: true,
      builder: (_) => ChatOrderPreviewSheet(noPesanan: number));
  }

  void _syncFallbackTimer() {
    _fallbackTimer?.cancel();
    _fallbackTimer = null;
    if (!mounted || !_appActive || _accessRevoked) return;
    final healthy = _reverb?.isSubscribed == true;
    final interval = healthy ? const Duration(seconds: 60) :
        const Duration(seconds: 12);
    _fallbackTimer = Timer.periodic(interval, (_) {
      if (mounted &&
          _appActive &&
          _token != null &&
          !_loading &&
          !_latestRequestRunning) {
        _loadDetail();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (!active) _stopTyping();
    _appActive = active;
    _syncFallbackTimer();
    if (!active) {
      _disposePresence();
      _reconnectTimer?.cancel();
      return;
    }
    if (!mounted || _token == null || _accessRevoked) {
      return;
    }
    // Ambil pesan yang mungkin terlewat selama aplikasi di background.
    _loadDetail();
    _startPresence();
    if (_appKey.isNotEmpty && _reverb?.isSubscribed != true) {
      _reconnectNow();
    }
  }

  Future<void> _initialize() async {
    try {
      final token = await _storage.read(key: 'auth_token');
      final userId = await _storage.read(key: 'user_id');
      if (token == null || token.isEmpty) {
        throw Exception('Sesi login tidak tersedia. Silakan login kembali.');
      }
      if (!mounted) {
        return;
      }
      _token = token;
      _myUserId = int.tryParse(userId ?? '');
      if (_myUserId == null) {
        throw StateError('ID pengguna tidak tersedia. Login ulang diperlukan.');
      }
      await _restoreDraft(_myUserId!);
      await _loadDetail();
      if (!mounted) {
        return;
      }
      if (_appKey.isNotEmpty) {
        await _connectRealtime();
      } else {
        setState(
          () => _realtimeStatus = 'Kunci Reverb belum diatur (REVERB_APP_KEY)',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = _readError(error);
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadDetail({int? beforeId}) async {
    if (_accessRevoked || _token == null) return;
    if (beforeId == null) {
      // Gabungkan pemicu refresh yang datang bersamaan, tanpa mengulang GET.
      if (_latestRequestRunning) return;
      _latestRequestRunning = true;
    } else {
      if (_loadingOlder) return;
      setState(() => _loadingOlder = true);
    }
    try {
      final response = await ApiClient.dio.get<dynamic>(
        '/chat-klarifikasi-packing/${widget.chatId}',
        queryParameters: beforeId == null ? null : {'before_id': beforeId},
        options: _authOptions,
      );
      final payload = _map(_map(response.data)['data']);
      final list = payload['pesan'];
      if (!mounted || _accessRevoked) {
        return;
      }
      setState(() {
        if (beforeId == null) _chat = _map(payload['chat']);
        if (list is List) {
          for (final raw in list) {
            final message = _map(raw);
            final id = _id(message);
            if (id > 0) {
              final previous = _byId[id];
              // Pertahankan informasi pesan dari response lebih lengkap.
              // dibaca_at lama bukan bukti semua anggota sudah membaca.
              _byId[id] = {...?previous, ...message};
            }
          }
        }
        _hasMore = payload['has_more'] == true;
        _error = null;
        _loading = false;
      });
      if (beforeId == null) {
        _scrollToBottom();
        _markVisibleMessagesRead();
      }
    } catch (error) {
      if (_isAccessError(error)) {
        await _revokeChatAccess(error);
      } else if (mounted && !_accessRevoked) {
        setState(() {
          _error = _readError(error);
          _loading = false;
        });
      }
    } finally {
      if (beforeId == null) {
        _latestRequestRunning = false;
      } else if (mounted) {
        setState(() => _loadingOlder = false);
      }
    }
  }

  Future<void> _connectRealtime() async {
    if (_accessRevoked || _connectingRealtime || !_appActive || !mounted) return;
    _connectingRealtime = true;
    try {
      await _messageSub?.cancel();
      await _readReceiptSub?.cancel();
      await _statusSub?.cancel();
      await _typingSub?.cancel();
      await _reverb?.dispose();

      final service = ChatReverbService(
        apiBaseUrl: _apiRoot,
        wsBaseUrl: _wsUrl,
        appKey: _appKey,
        authToken: _token!,
        chatId: widget.chatId,
      );
      _reverb = service;
      _messageSub = service.messages.listen((data) {
        if (!mounted) {
          return;
        }
        final id = _id(data);
        if (id <= 0) return;
        setState(() {
          // Event Reverb dan GET API boleh datang bersamaan: kunci berdasarkan ID.
          final previous = _byId[id];
          _byId[id] = {...?previous, ...data};
        });
        _scrollToBottom();
        _markVisibleMessagesRead();
      });
      // Setiap penerima memiliki cursor baca sendiri. Jangan pernah
      // mengubah dibaca_at pada pesan ketika satu akun membaca chat.
      _readReceiptSub = service.readReceipts.listen((data) {
        if (!mounted) return;
        final chatId = int.tryParse('${data['chat_id']}');
        final readerId = int.tryParse('${data['pembaca_user_id']}');
        final lastMessageId = int.tryParse('${data['last_message_id']}');
        if (chatId != widget.chatId || readerId == null ||
            readerId == _myUserId || lastMessageId == null ||
            lastMessageId <= 0) {
          return;
        }
        final previous = _readCursorByUser[readerId] ?? 0;
        if (lastMessageId > previous) {
          setState(() => _readCursorByUser[readerId] = lastMessageId);
        }
      });
      _typingSub = service.typings.listen((payload) {
        // Terima boolean, angka, atau string dari broadcaster Laravel.
        final nested = payload['data'];
        final data = nested is Map ? Map<String, dynamic>.from(nested) : payload;
        final id = int.tryParse('${data['user_id'] ?? data['userId'] ?? data['pengirim_user_id']}');
        final roomId = int.tryParse('${data['chat_id'] ?? data['chatId']}');
        if (!mounted || id == null || id == _myUserId ||
            (roomId != null && roomId != widget.chatId)) {
          return;
        }
        final raw = data['typing'] ?? data['is_typing'] ?? data['isTyping'];
        final active = raw == true || raw == 1 ||
            raw.toString().toLowerCase() == 'true' || raw.toString() == '1';
        setState(() {
          if (active) {
            _typingUsers[id] = DateTime.now();
            _typingNames[id] = (data['nama'] ?? data['name'] ??
                data['pengirim_nama'] ?? 'Pengguna').toString();
          } else {
            _typingUsers.remove(id);
            _typingNames.remove(id);
          }
        });
      });
      _statusSub = service.statuses.listen((status) {
        if (!mounted) {
          return;
        }
        setState(() => _realtimeStatus = status);
        if (status == 'terhubung') {
          _syncFallbackTimer();
          _reconnectTimer?.cancel();
          _retrySeconds = 5;
          _loadDetail();
          if (_presence == null || _presence?.isSocketAlive == false) {
            _disposePresence().then((_) {
              if (mounted && _appActive) _startPresence();
            });
          }
        } else if (status == 'terputus' ||
            status.startsWith('error') ||
            status.startsWith('gagal')) {
          _syncFallbackTimer();
          _scheduleReconnect();
        }
      });
      await service.connect();
    } catch (error) {
      if (mounted) {
        setState(() => _realtimeStatus = _readError(error));
        _scheduleReconnect();
      }
    } finally {
      _connectingRealtime = false;
    }
  }

  void _scheduleReconnect() {
    if (!mounted ||
        _accessRevoked ||
        !_appActive ||
        _appKey.isEmpty ||
        _reconnectTimer?.isActive == true) {
      return;
    }
    final delay = _retrySeconds;
    _retrySeconds = (_retrySeconds * 2).clamp(5, 30).toInt();
    _reconnectTimer = Timer(Duration(seconds: delay), _reconnectNow);
  }

  Future<void> _reconnectNow() async {
    _reconnectTimer?.cancel();
    if (!mounted ||
        _accessRevoked ||
        !_appActive ||
        _connectingRealtime ||
        _token == null ||
        _appKey.isEmpty ||
        _reverb?.isSubscribed == true) {
      return;
    }
    final service = _reverb;
    if (service == null) {
      await _connectRealtime();
      return;
    }
    _connectingRealtime = true;
    try {
      await service.connect();
    } catch (error) {
      if (mounted) {
        setState(() => _realtimeStatus = _readError(error));
        _scheduleReconnect();
      }
    } finally {
      _connectingRealtime = false;
    }
  }

  /// Menandai pesan masuk yang sudah muncul di layar sebagai dibaca.
  /// Tanpa perubahan database; memakai endpoint Laravel yang sudah tersedia.
  Future<void> _markVisibleMessagesRead() async {
    if (!mounted ||
        _accessRevoked ||
        !_appActive ||
        _token == null ||
        _myUserId == null ||
        _readRequestInFlight ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }

    // Cursor per pengguna: jangan gunakan dibaca_at historis/global.
    // Yang dikirim adalah ID pesan masuk terbesar yang telah tampil.
    int lastIncomingId = 0;
    for (final message in _byId.values) {
      final senderId = int.tryParse('${message['pengirim_user_id']}');
      final id = _id(message);
      if (senderId != null && senderId != _myUserId &&
          id > lastIncomingId) {
        lastIncomingId = id;
      }
    }
    if (lastIncomingId <= _lastReadAckId) return;

    _readRequestInFlight = true;
    try {
      final response = await ApiClient.dio.post<dynamic>(
        '/chat-klarifikasi-packing/${widget.chatId}/dibaca',
        data: {'last_message_id': lastIncomingId},
        options: _authOptions,
      );
      if (!mounted) return;
      final responseData = _map(_map(response.data)['data']);
      final ackId = int.tryParse('${responseData['last_message_id']}') ?? lastIncomingId;
      if (ackId > _lastReadAckId) _lastReadAckId = ackId;
    } catch (_) {
      // Jangan hentikan Chat. Percobaan ulang dilakukan pada refresh berikutnya.
    } finally {
      _readRequestInFlight = false;
      if (mounted && _appActive &&
          ModalRoute.of(context)?.isCurrent == true) {
        final newestIncoming = _byId.values.where((message) {
          final senderId = int.tryParse('${message['pengirim_user_id']}');
          return senderId != null && senderId != _myUserId;
        }).fold<int>(0, (maxId, message) =>
            _id(message) > maxId ? _id(message) : maxId);
        if (newestIncoming > _lastReadAckId &&
            lastIncomingId <= _lastReadAckId) {
          _markVisibleMessagesRead();
        }
      }
    }
  }

  int _readerCountFor(int messageId) => _readCursorByUser.values
      .where((lastId) => lastId >= messageId).length;

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _sendMessage() async {
    _stopTyping();
    final message = _input.text.trim();
    final photo = _selectedPhoto;
    final replyId = _replyTo == null ? null : _id(_replyTo!);
    final mentions = _activeMentionIds;
    if (_accessRevoked || _sending || (message.isEmpty && photo == null) ||
        _chat?['status'] == 'selesai') {
      return;
    }
    setState(() { _sending = true; _sendNotice = null; });
    try {
      // UUID retry terikat pada isi, lampiran, reply dan daftar mention.
      final signature = jsonEncode({
        'text': message, 'photo': photo?.path, 'reply_to_id': replyId,
        'mentions': [...mentions]..sort(),
      });
      final messageId = await _idForMessage(signature);
      final data = <String, dynamic>{
        'pesan': message, 'client_message_id': messageId,
        if (replyId != null && replyId > 0) 'reply_to_id': replyId,
      };
      for (var i = 0; i < mentions.length; i++) {
        data['mentions[$i]'] = mentions[i];
      }
      if (photo != null) {
        data['media'] = await MultipartFile.fromFile(photo.path,
            filename: photo.name);
      }
      final response = await ApiClient.dio.post<dynamic>(
        '/chat-klarifikasi-packing/${widget.chatId}/pesan',
        data: FormData.fromMap(data),
        options: _authOptions.copyWith(contentType: 'multipart/form-data'),
      );
      final sent = _map(_map(response.data)['data']);
      if (_id(sent) <= 0) {
        throw const FormatException('ID pesan tidak ditemukan dalam respons.');
      }
      if (!mounted || _accessRevoked) return;
      setState(() {
        _byId[_id(sent)] = {...?_byId[_id(sent)], ...sent};
        _chat = {...?_chat, 'status': _myUserId == _chat?['cs_user_id']
            ? 'dibalas' : 'menunggu_jawaban'};
      });
      await _clearDeliveredMessage();
      _scrollToBottom();
    } catch (error) {
      if (_isAccessError(error)) {
        await _revokeChatAccess(error);
        return;
      }
      if (!mounted) return;
      setState(() {
        _sendNotice = 'Pengiriman belum dapat dipastikan: ${_readError(error)}. '
            'Periksa riwayat sebelum mengirim ulang. Jika payload sama, '
            'ID pesan yang sama akan digunakan.';
      });
      await _loadDetail();
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _loadOlder() async {
    if (!_hasMore || _byId.isEmpty) return;
    await _loadDetail(beforeId: _messages.first['id'] as int?);
  }

  Future<void> _finish() async {
    if (_closing) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Selesaikan klarifikasi?'),
        content: const Text(
          'Chat yang sudah selesai tidak bisa menerima pesan baru.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Selesaikan'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _closing = true);
    try {
      await ApiClient.dio.post<dynamic>(
        '/chat-klarifikasi-packing/${widget.chatId}/selesai',
        options: _authOptions,
      );
      if (!mounted) {
        return;
      }
      setState(() => _chat = {...?_chat, 'status': 'selesai'});
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_readError(error))));
      }
    } finally {
      if (mounted) setState(() => _closing = false);
    }
  }

  String _clock(Object? raw) {
    final value = DateTime.tryParse(raw?.toString() ?? '');
    if (value == null) return '';
    final local = value.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _reconnectTimer?.cancel();
    _fallbackTimer?.cancel();
    _draftTimer?.cancel();
    _mentionTimer?.cancel();
    _typingStop?.cancel();
    _typingHeartbeat?.cancel();
    _typingExpiry?.cancel();
    _presenceRecoveryTimer?.cancel();
    if (_typingSent) _sendTyping(false);
    _presenceSub?.cancel();
    _presence?.dispose();
    // Simpan ketikan terakhir walau debounce belum selesai.
    if (_draftKey != null) {
      final draft = _input.text;
      if (draft.isEmpty) {
        _storage.delete(key: _draftKey!);
      } else {
        _storage.write(key: _draftKey!, value: draft);
      }
    }
    _input.removeListener(_onDraftChanged);
    _input.removeListener(_onTypingChanged);
    _messageSub?.cancel();
    _readReceiptSub?.cancel();
    _statusSub?.cancel();
    _typingSub?.cancel();
    _reverb?.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chat = _chat;
    final finished = chat?['status'] == 'selesai';
    final canFinish =
        _myUserId != null &&
        _myUserId == int.tryParse('${chat?['packing_user_id']}') &&
        !finished;
    if (_accessRevoked) {
      return Scaffold(
        appBar: AppBar(title: const Text('Chat Klarifikasi')),
        body: Center(child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.lock_outline, size: 42),
            const SizedBox(height: 12),
            Text(_error ?? 'Akses chat tidak tersedia.', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            Text(_sessionExpired
                ? 'Masuk kembali melalui halaman login aplikasi.'
                : 'Hubungi admin jika akses seharusnya masih diberikan.',
                textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(onPressed: () => Navigator.maybePop(context),
              child: const Text('Kembali')),
          ]),
        )),
      );
    }
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              chat == null ? 'Chat #${widget.chatId}' : 'Pesanan ${chat['no_pesanan']}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Row(children: [
              Icon(Icons.circle, size: 7,
                color: _typingUsers.isNotEmpty ? Colors.blue :
                  !_presenceReady ? Colors.grey :
                  _onlineUsers.keys.any((id) => id != _myUserId)
                    ? Colors.green : Colors.grey),
              const SizedBox(width: 5),
              Expanded(child: Text(
                _typingUsers.isNotEmpty
                  ? '${_typingUsers.keys.map((id) => _typingNames[id] ?? 'Pengguna').join(', ')} sedang mengetik...'
                  : !_presenceReady
                    ? 'Status online belum tersedia'
                    : _onlineUsers.entries.where((entry) => entry.key != _myUserId).isEmpty
                      ? 'Tidak ada pengguna lain online'
                      : 'Online: ${_onlineUsers.entries.where((entry) => entry.key != _myUserId).map((entry) => entry.value).join(', ')}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11,
                  fontStyle: _typingUsers.isNotEmpty ? FontStyle.italic : FontStyle.normal,
                  color: _typingUsers.isNotEmpty ? Colors.blue.shade700 : Colors.black54),
              )),
            ]),
          ],
        ),
        actions: [
          if (chat != null && (chat['no_pesanan']?.toString().isNotEmpty ?? false))
            IconButton(tooltip: 'Lihat pesanan',
              onPressed: _openOrderPreview,
              icon: const Icon(Icons.receipt_long_outlined)),
          if (canFinish)
            IconButton(tooltip: 'Selesaikan klarifikasi',
              onPressed: _closing ? null : _finish,
              icon: const Icon(Icons.task_alt)),
          IconButton(tooltip: 'Muat ulang',
            onPressed: _loading ? null : () => _loadDetail(),
            icon: const Icon(Icons.refresh)),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_realtimeStatus != 'terhubung')
              Material(
                color: Colors.orange.shade50,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
                  child: Row(children: [
                    const Icon(Icons.wifi_off, size: 14, color: Colors.orange),
                    const SizedBox(width: 7),
                    Expanded(child: Text('Real-time: $_realtimeStatus',
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11))),
                    if (_appKey.isNotEmpty)
                      IconButton(tooltip: 'Sambungkan ulang',
                        visualDensity: VisualDensity.compact,
                        onPressed: _connectingRealtime ? null : _reconnectNow,
                        icon: const Icon(Icons.sync, size: 18)),
                  ]),
                ),
              ),
            if (chat != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 5),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(spacing: 6, runSpacing: 4, children: [
                    Chip(label: Text('${chat['topik'] ?? 'Klarifikasi'}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11)),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: EdgeInsets.zero),
                    Chip(label: Text('${chat['status'] ?? ''}'.replaceAll('_', ' '),
                      style: const TextStyle(fontSize: 11)),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: EdgeInsets.zero),
                  ]),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_error!, style: const TextStyle(color: Colors.red)),
              ),
            if (_loading)
              const Expanded(child: Center(child: CircularProgressIndicator()))
            else
              Expanded(
                child: Column(
                  children: [
                    if (_hasMore)
                      TextButton(
                        onPressed: _loadingOlder ? null : _loadOlder,
                        child: Text(
                          _loadingOlder ? 'Memuat...' : 'Muat pesan sebelumnya',
                        ),
                      ),
                    Expanded(
                      child: _messages.isEmpty
                          ? const Center(child: Text('Belum ada pesan.'))
                          : ListView.builder(
                              controller: _scroll,
                              padding: const EdgeInsets.all(12),
                              itemCount: _messages.length,
                              itemBuilder: (context, index) {
                                final m = _messages[index];
                                final senderId = int.tryParse(
                                  '${m['pengirim_user_id']}',
                                );
                                final mine =
                                    senderId != null && senderId == _myUserId;
                                final sender = _map(m['pengirim']);
                                final name =
                                    sender['name']?.toString() ??
                                    m['pengirim_nama']?.toString() ??
                                    'Pengguna';
                                return Align(
                                  alignment: mine
                                      ? Alignment.centerRight
                                      : Alignment.centerLeft,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(14),
                                    onLongPress: finished ? null : () =>
                                      setState(() => _replyTo = m),
                                    child: Container(
                                      constraints: BoxConstraints(
                                      maxWidth:
                                          MediaQuery.sizeOf(context).width *
                                          .80,
                                    ),
                                    margin: const EdgeInsets.symmetric(
                                      vertical: 3,
                                    ),
                                    padding: const EdgeInsets.fromLTRB(11, 8, 11, 7),
                                    decoration: BoxDecoration(
                                      color: mine
                                          ? const Color(0xFFD9F7E9)
                                          : const Color(0xFFF1F3F5),
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          name,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 11,
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        if (m['reply_to'] is Map) ...[
                                          _replyPreview(_map(m['reply_to'])),
                                          const SizedBox(height: 6),
                                        ],
                                        if (_mediaUri(m) case final uri?) ...[
                                          InkWell(
                                            onTap: () => _previewMedia(uri),
                                            child: ClipRRect(
                                              borderRadius: BorderRadius.circular(8),
                                              child: Image.network(uri.toString(),
                                                headers: {'Authorization': 'Bearer $_token'},
                                                width: 220, height: 190,
                                                fit: BoxFit.cover,
                                                errorBuilder: (context, error, stackTrace) =>
                                                    const SizedBox(height: 70,
                                                      child: Center(child: Text('Foto tidak tersedia'))),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(height: 5),
                                        ],
                                        if ('${m['pesan'] ?? ''}'.trim().isNotEmpty)
                                          Text('${m['pesan'] ?? ''}'),
                                        Align(
                                          alignment: Alignment.centerRight,
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                _clock(m['created_at']),
                                                style: const TextStyle(
                                                  fontSize: 10,
                                                  color: Colors.black54,
                                                ),
                                              ),
                                              if (mine) ...[
                                                const SizedBox(width: 5),
                                                // Centang global tidak mewakili baca individual.
                                                Icon(
                                                  _readerCountFor(_id(m)) > 0
                                                      ? Icons.done_all
                                                      : Icons.done,
                                                  size: 15,
                                                  color: _readerCountFor(_id(m)) > 0
                                                      ? Colors.blue
                                                      : Colors.black54,
                                                ),
                                                if (_readerCountFor(_id(m)) > 0) ...[
                                                  const SizedBox(width: 3),
                                                  Text(
                                                    '${_readerCountFor(_id(m))}',
                                                    style: const TextStyle(
                                                      fontSize: 10, color: Colors.blue,
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            if (_sendNotice != null && !finished)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Text(
                  _sendNotice!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (finished)
              const Padding(
                padding: EdgeInsets.all(14),
                child: Text(
                  'Klarifikasi telah selesai. Pesan baru dinonaktifkan.',
                ),
              )
            else if (!_loading && _error == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 5, 8, 7),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (_replyTo != null) ...[
                    _replyPreview(_replyTo!, composer: true),
                    const SizedBox(height: 5),
                  ],
                  if (_selectedPhoto != null)
                    Row(children: [
                      const Icon(Icons.image_outlined),
                      const SizedBox(width: 6),
                      Expanded(child: Text(_selectedPhoto!.name,
                        maxLines: 1, overflow: TextOverflow.ellipsis)),
                      IconButton(tooltip: 'Hapus foto',
                        onPressed: _sending ? null : () =>
                            setState(() => _selectedPhoto = null),
                        icon: const Icon(Icons.close)),
                    ]),
                  if (_mentionQuery != null && _mentionSuggestions.isNotEmpty)
                    ConstrainedBox(constraints: const BoxConstraints(maxHeight: 152),
                      child: ListView.builder(shrinkWrap: true,
                        itemCount: _mentionSuggestions.length,
                        itemBuilder: (_, index) {
                          final user = _mentionSuggestions[index];
                          return ListTile(dense: true,
                            leading: const Icon(Icons.alternate_email),
                            title: Text('${user['name'] ?? ''}'),
                            subtitle: Text('${user['role'] ?? ''}'),
                            onTap: () => _chooseMention(user));
                        }),
                    ),
                  Row(children: [
                    IconButton(
                      tooltip: 'Tambah foto',
                      onPressed: _sending ? null : _pickChatPhoto,
                      icon: const Icon(Icons.add_photo_alternate_outlined)),
                    Expanded(child: TextField(
                      enabled: !_sending,
                      controller: _input,
                      minLines: 1, maxLines: 4, maxLength: 10000,
                      textInputAction: TextInputAction.newline,
                      decoration: const InputDecoration(
                        hintText: 'Pesan atau @nama...',
                        isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                        border: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(22))), counterText: ''),
                    )),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: 'Kirim pesan',
                      onPressed: _sending ? null : _sendMessage,
                      icon: _sending
                          ? const SizedBox(height: 18, width: 18,
                              child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.send)),
                  ]),
                ]),
              ),
          ],
        ),
      ),
    );
  }
}