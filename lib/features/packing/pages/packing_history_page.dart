import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../../app/app_theme.dart';
import '../../../core/network/api_client.dart';
import '../../../core/events/packing_history_updates.dart';

class PackingHistoryPage extends StatefulWidget {
  const PackingHistoryPage({super.key, this.isActive = false});

  final bool isActive;

  @override
  State<PackingHistoryPage> createState() => _PackingHistoryPageState();
}

class _PackingHistoryPageState extends State<PackingHistoryPage>
    with WidgetsBindingObserver {
  static const _storage = FlutterSecureStorage();
  final _searchController = TextEditingController();
  final _listController = ScrollController();
  static const int _pageSize = 50;
  int _currentPage = 1;
  final List<Map<String, dynamic>> _orders = [];
  // Cache filter lokal agar ribuan resi tidak disaring ulang setiap rebuild.
  int _ordersRevision = 0;
  int _cachedOrdersRevision = -1;
  String? _cachedPlatform;
  String? _cachedChannel;
  List<Map<String, dynamic>>? _cachedFilteredOrders;

  Timer? _searchTimer;
  Timer? _refreshTimer;
  String? _token;
  String? _platform;
  String? _error;
  bool _loading = true;
  int _requestSequence = 0;
  int _activeRequests = 0;
  CancelToken? _historyCancelToken;
  bool _appResumed = true;
  bool _initialized = false;

  // Polling otomatis lebih jarang agar tidak mengambil ribuan pesanan
  // setiap 5 detik. Hindari mengubah daftar saat pengguna berinteraksi.
  static const _autoRefreshInterval = Duration(seconds: 30);
  static const _interactionQuietPeriod = Duration(seconds: 8);
  DateTime? _lastUserInteraction;

  void _markUserInteraction() => _lastUserInteraction = DateTime.now();

  bool get _userRecentlyActive => _lastUserInteraction != null &&
      DateTime.now().difference(_lastUserInteraction!) < _interactionQuietPeriod;

  // Diagnostik hanya untuk build Profile; tidak mengubah alur aplikasi.
  Timer? _scrollIdleTimer;
  bool _scrollMeasuring = false;
  int _scrollFrames = 0;
  int _scrollOver16 = 0;
  int _scrollOver32 = 0;
  double _scrollMaxBuildMs = 0;
  double _scrollMaxRasterMs = 0;
  double _scrollMaxTotalMs = 0;

  void _onScrollActivity() {
    if (!mounted || !widget.isActive || !_appResumed) return;
    _markUserInteraction();
    if (!kProfileMode) return;
    if (!_scrollMeasuring) {
      _scrollMeasuring = true;
      _scrollFrames = _scrollOver16 = _scrollOver32 = 0;
      _scrollMaxBuildMs = _scrollMaxRasterMs = _scrollMaxTotalMs = 0;
    }
    _scrollIdleTimer?.cancel();
    _scrollIdleTimer = Timer(const Duration(milliseconds: 500), _finishScrollMeasure);
  }

  void _onFrameTimings(List<FrameTiming> timings) {
    if (!kProfileMode || !_scrollMeasuring || !widget.isActive || !_appResumed) return;
    for (final frame in timings) {
      final build = frame.buildDuration.inMicroseconds / 1000.0;
      final raster = frame.rasterDuration.inMicroseconds / 1000.0;
      final total = frame.totalSpan.inMicroseconds / 1000.0;
      _scrollFrames++;
      if (total > 16) _scrollOver16++;
      if (total > 32) _scrollOver32++;
      if (build > _scrollMaxBuildMs) _scrollMaxBuildMs = build;
      if (raster > _scrollMaxRasterMs) _scrollMaxRasterMs = raster;
      if (total > _scrollMaxTotalMs) _scrollMaxTotalMs = total;
    }
  }

  void _finishScrollMeasure() {
    _scrollIdleTimer?.cancel();
    _scrollIdleTimer = null;
    if (!_scrollMeasuring) return;
    _scrollMeasuring = false;
    if (!kProfileMode) return;
    debugPrint('[HistoryPerf] scroll: frame=$_scrollFrames; '
        '>16ms=$_scrollOver16; >32ms=$_scrollOver32; '
        'maxBuild=${_scrollMaxBuildMs.toStringAsFixed(1)}ms; '
        'maxRaster=${_scrollMaxRasterMs.toStringAsFixed(1)}ms; '
        'maxTotal=${_scrollMaxTotalMs.toStringAsFixed(1)}ms; '
        'page=$_currentPage');
  }


  void _onPackingScanComplete() {
    if (mounted && widget.isActive && _appResumed && _token != null) {
      _loadHistory(silent: true);
    }
  }
  String _selectedChannel = 'SEMUA';
  DateTime? _selectedDate;

  static const _channels = ['SEMUA', 'META', 'SHOPEE', 'TIKTOK'];

  static Map<String, dynamic> _map(Object? value) => value is Map
      ? Map<String, dynamic>.from(value)
      : <String, dynamic>{};

  static String _text(Object? value, {String fallback = '-'}) {
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? fallback : result;
  }

  static String _two(int number) => number.toString().padLeft(2, '0');

  static String _apiDate(DateTime date) =>
      '${date.year}-${_two(date.month)}-${_two(date.day)}';

  static String _displayDate(DateTime date) =>
      '${_two(date.day)}/${_two(date.month)}/${date.year}';

  static String _apiError(Object error) {
    if (error is DioException) {
      final body = _map(error.response?.data);
      final message = body['message']?.toString();
      if (message != null && message.isNotEmpty) return message;
      if (error.response?.statusCode == 401) {
        return 'Sesi login tidak valid. Silakan login kembali.';
      }
      return 'Gagal mengambil riwayat (HTTP ${error.response?.statusCode ?? '-'}).';
    }
    return error.toString().replaceFirst('Exception: ', '');
  }

  Options get _authOptions => Options(headers: {
        'Authorization': 'Bearer $_token',
        'Accept': 'application/json',
      });

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    packingHistoryUpdates.addListener(_onPackingScanComplete);
    _listController.addListener(_onScrollActivity);
    if (kProfileMode) {
      SchedulerBinding.instance.addTimingsCallback(_onFrameTimings);
    }
    if (widget.isActive) _activateHistory();
  }

  void _activateHistory() {
    if (!_initialized) {
      _initialized = true;
      _initialize();
    } else if (_token != null) {
      // Permintaan lama sudah dibatalkan saat tab ditinggalkan.
      _loadHistory(silent: _orders.isNotEmpty);
    }
    _configureRefreshTimer();
  }

  void _cancelHistoryRequest({String reason = 'tab/background'}) {
    // Respons dari tab sebelumnya tidak boleh memperbarui halaman sekarang.
    _requestSequence++;
    final token = _historyCancelToken;
    _historyCancelToken = null;
    if (token != null && !token.isCancelled) {
      token.cancel('Riwayat Packing tidak aktif');
      if (kProfileMode) {
        debugPrint('[HistoryPerf] request: dibatalkan ($reason)');
      }
    }
  }

  // Riwayat polling hanya saat tab Riwayat terlihat dan aplikasi foreground.
  void _configureRefreshTimer() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    if (!mounted || !widget.isActive || !_appResumed) return;
    _refreshTimer = Timer.periodic(_autoRefreshInterval, (_) {
      if (!mounted || !widget.isActive || !_appResumed || _loading ||
          _activeRequests != 0 || _token == null || _userRecentlyActive) {
        return;
      }
      _loadHistory(silent: true, background: true);
    });
  }

  @override
  void didUpdateWidget(covariant PackingHistoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive != widget.isActive) {
      if (widget.isActive && _appResumed) {
        _activateHistory();
      } else {
        _refreshTimer?.cancel();
        _refreshTimer = null;
        _cancelHistoryRequest();
        _finishScrollMeasure();
      }
    }
  }

  Future<void> _initialize() async {
    try {
      final token = await _storage.read(key: 'auth_token');
      final platform = await _storage.read(key: 'user_platform');
      if (token == null || token.isEmpty) {
        throw Exception('Sesi login tidak ditemukan. Silakan login kembali.');
      }
      if (!mounted) return;
      _token = token;
      _platform = platform?.toLowerCase();
      // Pembacaan secure storage boleh selesai setelah tab ditinggalkan.
      if (widget.isActive && _appResumed) {
        await _loadHistory();
      }
    } catch (error) {
      if (!mounted) return;
      if (!widget.isActive || !_appResumed) {
        _initialized = false;
        return;
      }
      setState(() {
        _error = _apiError(error);
        _loading = false;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appResumed = state == AppLifecycleState.resumed;
    if (_appResumed && widget.isActive) {
      _activateHistory();
    } else {
      _refreshTimer?.cancel();
      _refreshTimer = null;
      _cancelHistoryRequest();
      _finishScrollMeasure();
    }
  }

  Future<void> _loadHistory({bool silent = false, bool background = false}) async {
    if (!mounted || !widget.isActive || !_appResumed || _token == null ||
        (background && _activeRequests > 0)) {
      return;
    }
    // Hanya request terbaru yang boleh mengubah state dan daftar.
    _cancelHistoryRequest(reason: 'request terbaru');
    final requestId = ++_requestSequence;
    final cancelToken = CancelToken();
    _historyCancelToken = cancelToken;
    final requestWatch = kProfileMode ? (Stopwatch()..start()) : null;
    _activeRequests++;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final search = _searchController.text.trim();
      final response = await ApiClient.dio.get<dynamic>(
        '/packing/riwayat',
        queryParameters: {
          if (search.isNotEmpty) 'search': search,
          // Di backend saat ini 'tanggal' memfilter batas_kirim_at,
          // bukan tanggal aktual saat paket di-scan.
          if (_selectedDate != null) 'tanggal': _apiDate(_selectedDate!),
          if (_selectedChannel == 'SHOPEE') 'marketplace': 'Shopee',
          if (_selectedChannel == 'TIKTOK') 'marketplace': 'TikTok',
        },
        options: _authOptions,
        cancelToken: cancelToken,
      );
      final payload = _map(response.data);
      if (payload['success'] != true) {
        throw Exception(_text(payload['message'], fallback: 'Gagal mengambil riwayat.'));
      }
      final raw = payload['data'];
      if (raw is! List) {
        throw Exception('Format data riwayat tidak sesuai respons API.');
      }
      if (!mounted || !widget.isActive || !_appResumed ||
          cancelToken.isCancelled || requestId != _requestSequence) {
        return;
      }
      // Jika pengguna mulai scroll/pindah halaman sewaktu request polling
      // berlangsung, pertahankan daftar agar posisi dan kartu tidak berubah.
      if (background && _userRecentlyActive) return;
      if (kProfileMode) {
        debugPrint('[HistoryPerf] API: ${requestWatch!.elapsedMilliseconds}ms; '
            'rows=${raw.length}; background=$background; silent=$silent');
      }
      setState(() {
        _orders
          ..clear()
          ..addAll(raw.map(_map));
        _ordersRevision++;
        // Page disesuaikan jika hasil refresh lebih sedikit.
        final filteredCount = _filteredOrders.length;
        final lastPage = filteredCount == 0
            ? 1
            : ((filteredCount - 1) ~/ _pageSize) + 1;
        if (_currentPage > lastPage) _currentPage = lastPage;
        _error = null;
      });
    } catch (error) {
      if (error is DioException && CancelToken.isCancel(error)) return;
      if (!mounted || !widget.isActive || !_appResumed ||
          requestId != _requestSequence) {
        return;
      }
      // Hindari menghilangkan daftar yang sudah tampil karena gagal refresh
      // jaringan sesaat. Error tetap terlihat pada pencarian manual.
      if (!background) {
        setState(() {
          if (!silent) {
            _orders.clear();
            _ordersRevision++;
          }
          _error = _apiError(error);
        });
      }
    } finally {
      _activeRequests--;
      if (identical(_historyCancelToken, cancelToken)) {
        _historyCancelToken = null;
      }
      if (mounted && widget.isActive && _appResumed &&
          requestId == _requestSequence && !silent) {
        setState(() => _loading = false);
      }
    }
  }

  void _onSearchChanged(String _) {
    _markUserInteraction();
    setState(() => _currentPage = 1);
    _searchTimer?.cancel();
    _searchTimer = Timer(const Duration(milliseconds: 450), _loadHistory);
  }

  Future<void> _chooseDate() async {
    final now = DateTime.now();
    final chosen = await showDatePicker(
      context: context,
      initialDate: _selectedDate ?? now,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 5),
    );
    if (!mounted || chosen == null) return;
    _markUserInteraction();
    setState(() {
      _selectedDate = chosen;
      _currentPage = 1;
    });
    await _loadHistory();
  }

  void _resetFilters() {
    _markUserInteraction();
    _searchTimer?.cancel();
    _searchController.clear();
    setState(() {
      _selectedChannel = 'SEMUA';
      _selectedDate = null;
      _currentPage = 1;
    });
    _loadHistory();
  }

  String _channel(Map<String, dynamic> order) {
    if (_text(order['platform'], fallback: '').toLowerCase() == 'meta') {
      return 'META';
    }
    final marketplace = _text(order['marketplace'], fallback: '').toUpperCase();
    if (marketplace == 'SHOPEE' || marketplace == 'TIKTOK') return marketplace;
    return 'MARKETPLACE';
  }

  List<Map<String, dynamic>> get _filteredOrders {
    if (_cachedFilteredOrders != null &&
        _cachedOrdersRevision == _ordersRevision &&
        _cachedPlatform == _platform &&
        _cachedChannel == _selectedChannel) {
      return _cachedFilteredOrders!;
    }
    // Hak akses tetap ditentukan backend; filter ini hanya untuk tampilan.
    final filterWatch = kProfileMode ? (Stopwatch()..start()) : null;
    final filtered = _orders.where((order) {
      if (_platform == 'marketplace' &&
          _text(order['platform']).toLowerCase() == 'meta') {
        return false;
      }
      if (_selectedChannel == 'SEMUA') return true;
      return _channel(order) == _selectedChannel;
    }).toList();
    if (kProfileMode) {
      debugPrint('[HistoryPerf] filter: ${filterWatch!.elapsedMicroseconds / 1000.0}ms; '
          'input=${_orders.length}; output=${filtered.length}; '
          'channel=$_selectedChannel');
    }
    _cachedFilteredOrders = filtered;
    _cachedOrdersRevision = _ordersRevision;
    _cachedPlatform = _platform;
    _cachedChannel = _selectedChannel;
    return filtered;
  }

  // Pagination lokal: hasil API tetap utuh, hanya 50 kartu yang ditampilkan.
  void _changePage(int newPage, int pageCount) {
    if (newPage < 1 || newPage > pageCount || newPage == _currentPage) return;
    _markUserInteraction();
    final switchWatch = kProfileMode ? (Stopwatch()..start()) : null;
    setState(() => _currentPage = newPage);
    if (kProfileMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        debugPrint('[HistoryPerf] page: $newPage/$pageCount; '
            'firstFrame=${switchWatch!.elapsedMilliseconds}ms');
      });
    }
    if (_listController.hasClients) {
      // Pindah ke atas agar kontrol dan kartu halaman baru terlihat.
      _listController.jumpTo(0);
    }
  }

  Widget _pageControls(int total, int page, int pageCount) {
    if (total == 0) return const SizedBox.shrink();
    final start = (page - 1) * _pageSize + 1;
    final end = page * _pageSize > total ? total : page * _pageSize;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(children: [
        Text('Menampilkan $start–$end dari $total resi',
            style: const TextStyle(fontSize: 12, color: Colors.black54)),
        const SizedBox(height: 7),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          OutlinedButton.icon(
            onPressed: page > 1 ? () => _changePage(page - 1, pageCount) : null,
            icon: const Icon(Icons.chevron_left, size: 18),
            label: const Text('Sebelumnya', style: TextStyle(fontSize: 12)),
          ),
          Text('$page / $pageCount', style: const TextStyle(
              fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.navy)),
          OutlinedButton.icon(
            onPressed: page < pageCount ? () => _changePage(page + 1, pageCount) : null,
            icon: const Icon(Icons.chevron_right, size: 18),
            label: const Text('Berikutnya', style: TextStyle(fontSize: 12)),
            iconAlignment: IconAlignment.end,
          ),
        ]),
      ]),
    );
  }

  Color _channelColor(String channel) {
    switch (channel) {
      case 'META':
        return const Color(0xFF1873B4);
      case 'SHOPEE':
        return const Color(0xFFE76A22);
      case 'TIKTOK':
        return const Color(0xFF0F6970);
      default:
        return AppTheme.primary;
    }
  }

  Widget _channelBadge(String channel) {
    final color = _channelColor(channel);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(channel,
          style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.bold)),
    );
  }

  Widget _detailRow(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 112,
              child: Text(label,
                  style: const TextStyle(fontSize: 12, color: Colors.black54))),
          Expanded(child: Text(value,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600))),
        ]),
      );

  void _showDetail(Map<String, dynamic> order) {
    final channel = _channel(order);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Detail Riwayat Pengiriman', style: TextStyle(
                  fontSize: 19, fontWeight: FontWeight.bold, color: AppTheme.navy)),
              const SizedBox(height: 15),
              Row(children: [
                Expanded(child: Text(_text(order['noResi']), style: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.bold, color: AppTheme.navy))),
                _channelBadge(channel),
              ]),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: const Color(0xFFEAF7F0),
                    borderRadius: BorderRadius.circular(11)),
                child: const Row(children: [
                  Icon(Icons.check_circle, color: Color(0xFF0B8B65)),
                  SizedBox(width: 9),
                  Expanded(child: Text('Dikirim Internal',
                      style: TextStyle(color: Color(0xFF0B8B65),
                          fontWeight: FontWeight.bold))),
                ]),
              ),
              const SizedBox(height: 18),
              _detailRow('Nomor Resi', _text(order['noResi'])),
              _detailRow('Pesanan', _text(order['noPesanan'])),
              _detailRow('Pembeli', _text(order['pembeli'])),
              _detailRow('Platform', _text(order['platform'])),
              _detailRow('Marketplace', _text(order['marketplace'])),
              _detailRow('Kurir', _text(order['kurir'])),
              const SizedBox(height: 12),
              const Text(
                'Riwayat ini mencatat status Dikirim Internal, bukan bukti '
                'paket sudah diterima ekspedisi atau pembeli.',
                style: TextStyle(color: Colors.black54, fontSize: 11, height: 1.5),
              ),
              const SizedBox(height: 16),
              SizedBox(width: double.infinity, child: FilledButton(
                onPressed: () => Navigator.pop(sheetContext),
                child: const Text('Tutup Detail'),
              )),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _historyCard(Map<String, dynamic> order) {
    final channel = _channel(order);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE5EBF2)),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _showDetail(order),
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.all(15),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(_text(order['noResi']),
                    style: const TextStyle(fontSize: 14,
                        fontWeight: FontWeight.bold, color: AppTheme.navy))),
                _channelBadge(channel),
              ]),
              const SizedBox(height: 11),
              Text(_text(order['pembeli']),
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Text('Pesanan: ${_text(order['noPesanan'])}',
                  style: const TextStyle(fontSize: 12, color: Color(0xFF61758A))),
              const SizedBox(height: 10),
              _detailRow('Kurir', _text(order['kurir'])),
              const Divider(height: 15),
              Row(children: [
                const Icon(Icons.check_circle, size: 16, color: Color(0xFF0B8B65)),
                const SizedBox(width: 5),
                const Expanded(child: Text('Dikirim Internal', style: TextStyle(
                    color: Color(0xFF0B8B65), fontSize: 11, fontWeight: FontWeight.bold))),
                const Text('Lihat Detail', style: TextStyle(
                    color: AppTheme.primary, fontSize: 11,
                    fontWeight: FontWeight.w600)),
                const Icon(Icons.chevron_right, color: AppTheme.primary, size: 18),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _cancelHistoryRequest();
    _searchTimer?.cancel();
    _refreshTimer?.cancel();
    _finishScrollMeasure();
    _listController.removeListener(_onScrollActivity);
    if (kProfileMode) {
      SchedulerBinding.instance.removeTimingsCallback(_onFrameTimings);
    }
    WidgetsBinding.instance.removeObserver(this);
    packingHistoryUpdates.removeListener(_onPackingScanComplete);
    _searchController.dispose();
    _listController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final orders = _filteredOrders;
    final pageCount = orders.isEmpty ? 1 : ((orders.length - 1) ~/ _pageSize) + 1;
    final page = _currentPage > pageCount ? pageCount : _currentPage;
    final startIndex = (page - 1) * _pageSize;
    final visibleCount = _loading || _error != null
        ? 0
        : (orders.length - startIndex > _pageSize
            ? _pageSize
            : orders.length - startIndex);
    return SafeArea(
      child: Column(children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(18, 20, 18, 24),
          decoration: const BoxDecoration(
            gradient: LinearGradient(colors: [Color(0xFF103961), Color(0xFF145B91)]),
            borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
          ),
          child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Riwayat Pengiriman', style: TextStyle(
                fontSize: 23, fontWeight: FontWeight.bold, color: Colors.white)),
            SizedBox(height: 6),
            Text('Pesanan yang sudah diproses secara internal',
                style: TextStyle(fontSize: 12, color: Color(0xFFD2E5F7))),
          ]),
        ),
        Expanded(child: RefreshIndicator(
          onRefresh: _loadHistory,
          // Kartu riwayat dibuat secara lazy agar ribuan resi tidak dirender sekaligus.
          // API dan filter tidak berubah; ini hanya optimasi rendering Flutter.
          child: ListView.builder(
            controller: _listController,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(15),
            itemCount: visibleCount + 2,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
              Container(
                padding: const EdgeInsets.all(15),
                decoration: BoxDecoration(color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: const Color(0xFFE5EBF2))),
                child: Row(children: [
                  const Icon(Icons.local_shipping_outlined,
                      color: Color(0xFF0B8B65), size: 31),
                  const SizedBox(width: 13),
                  Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${orders.length}', style: const TextStyle(
                        fontSize: 25, fontWeight: FontWeight.bold, color: AppTheme.navy)),
                    const Text('Resi Dikirim Internal',
                        style: TextStyle(color: Colors.black54, fontSize: 12)),
                  ]),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Muat ulang',
                    onPressed: _loading ? null : _loadHistory,
                    icon: const Icon(Icons.refresh),
                  ),
                ]),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: const Color(0xFFE5EBF2))),
                child: Column(children: [
                  TextField(
                    controller: _searchController,
                    onChanged: _onSearchChanged,
                    onSubmitted: (_) {
                      _markUserInteraction();
                      _searchTimer?.cancel();
                      setState(() => _currentPage = 1);
                      _loadHistory();
                    },
                    decoration: InputDecoration(
                      hintText: 'Cari resi / nomor / pembeli...',
                      hintStyle: const TextStyle(fontSize: 12),
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _searchController.text.isEmpty ? null : IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _markUserInteraction();
                          _searchController.clear();
                          _searchTimer?.cancel();
                          setState(() => _currentPage = 1);
                          _loadHistory();
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    key: ValueKey(_selectedChannel),
                    initialValue: _selectedChannel,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Filter Channel',
                      prefixIcon: Icon(Icons.storefront_outlined),
                    ),
                    items: _channels
                        .where((channel) => _platform != 'marketplace' || channel != 'META')
                        .map((channel) => DropdownMenuItem(
                          value: channel,
                          child: Text(channel == 'SEMUA' ? 'Semua Channel' : channel),
                        )).toList(),
                    onChanged: (value) {
                      if (value == null) return;
                      _markUserInteraction();
                      setState(() {
                        _selectedChannel = value;
                        _currentPage = 1;
                      });
                      _loadHistory();
                    },
                  ),
                  const SizedBox(height: 12),
                  SizedBox(width: double.infinity, child: OutlinedButton.icon(
                    onPressed: _chooseDate,
                    icon: const Icon(Icons.calendar_month_outlined),
                    label: Text(_selectedDate == null
                        ? 'Filter Tanggal Batas Kirim'
                        : 'Batas kirim: ${_displayDate(_selectedDate!)}'),
                  )),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _resetFilters,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Reset Filter'),
                    ),
                  ),
                ]),
              ),
              const SizedBox(height: 18),
              Row(children: [
                const Expanded(child: Text('Daftar Riwayat', style: TextStyle(
                    fontSize: 17, fontWeight: FontWeight.bold, color: AppTheme.navy))),
                Text('${orders.length} resi', style: const TextStyle(
                    fontSize: 12, color: Colors.black54)),
              ]),
               const SizedBox(height: 12),
               if (!_loading && _error == null)
                 _pageControls(orders.length, page, pageCount),
               if (_loading) const Padding(
                padding: EdgeInsets.symmetric(vertical: 35),
                child: Center(child: CircularProgressIndicator()),
              ) else ...[
                if (_error != null) ...[
                  Text(_error!, style: const TextStyle(color: Colors.red)),
                  const SizedBox(height: 10),
                  OutlinedButton(onPressed: _loadHistory,
                      child: const Text('Coba Lagi')),
                ] else if (orders.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 42),
                    child: Center(child: Text('Belum ada riwayat pengiriman.')),
                  ),
              ],
                  ],
                );
              }
              if (index <= visibleCount) {
                return _historyCard(orders[startIndex + index - 1]);
              }
               return Column(children: [
               if (!_loading && _error == null)
                 _pageControls(orders.length, page, pageCount),
               const SizedBox(height: 15),
              const Text(
                'Riwayat ditampilkan berdasarkan akun petugas Packing yang melakukan scan. '
                'Filter tanggal menggunakan batas kirim sesuai API Laravel.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: Colors.black45),
              ),
              const SizedBox(height: 20),
              ]);
            },
          ),
        )),
      ]),
    );
  }
}
