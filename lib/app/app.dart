import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'app_theme.dart';
import 'render_timing_probe.dart';
import '../features/auth/pages/login_page.dart';
import '../features/auth/services/auth_service.dart';
import '../features/auth/services/daily_session_service.dart';
import '../features/cs/pages/cs_shell.dart';
import '../features/chat/services/chat_global_inbox.dart';
import '../features/leader_cs/pages/leader_shell.dart';
import '../features/packing/pages/packing_shell.dart';
import '../features/supervisor/pages/supervisor_shell.dart';

// APLIKASI UTAMA + PEMERIKSAAN SESSION HARIAN
class DahaDigitalKreasiApp extends StatefulWidget {
  const DahaDigitalKreasiApp({super.key});

  @override
  State<DahaDigitalKreasiApp> createState() => _DahaDigitalKreasiAppState();
}

class _DahaDigitalKreasiAppState extends State<DahaDigitalKreasiApp>
    with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  final AuthService _authService = AuthService();
  late final RenderTimingProbe _renderProbe;

  Timer? _sessionTimer;
  bool _checkingSession = false;
  bool _appResumed = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _renderProbe = RenderTimingProbe()..start('startup');

    // Jadwalkan pemeriksaan sekali saat tanggal WIB berganti.
    _scheduleSessionCheck();

    // Saat startup AuthGate sudah mengecek token, tanggal sesi, dan /me.
    // Hindari pemeriksaan paralel yang membaca secure storage dua kali.
    // Timer tengah malam dan pemeriksaan saat foreground tetap berjalan.
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    debugPrint('[RenderCheck] lifecycle: ${state.name}');
    _appResumed = state == AppLifecycleState.resumed;

    // Hindari timer bekerja ketika aplikasi tidak aktif.
    if (!_appResumed) {
      _renderProbe.stop(reason: 'background');
      _sessionTimer?.cancel();
      _sessionTimer = null;
      return;
    }

    // Ukur frame setelah resume tanpa mengubah perilaku sesi.
    _renderProbe.start('resume');
    // Periksa session ketika aplikasi kembali dan siapkan timer WIB.
    _scheduleSessionCheck();
    _checkDailySession();
  }

  // JADWALKAN PEMERIKSAAN DI PERGANTIAN TANGGAL WIB (UTC+7)
  void _scheduleSessionCheck() {
    _sessionTimer?.cancel();
    if (!mounted || !_appResumed) return;

    final nowUtc = DateTime.now().toUtc();
    final nowWib = nowUtc.add(const Duration(hours: 7));
    final nextMidnightUtc = DateTime.utc(
      nowWib.year,
      nowWib.month,
      nowWib.day + 1,
    ).subtract(const Duration(hours: 7));
    final delay = nextMidnightUtc.difference(nowUtc);

    _sessionTimer = Timer(delay + const Duration(seconds: 1), () {
      if (!mounted || !_appResumed) return;
      _scheduleSessionCheck();
      _checkDailySession();
    });
  }

  // CEK MASA BERLAKU SESSION HARIAN
  Future<void> _checkDailySession() async {
    if (!mounted || !_appResumed || _checkingSession) return;

    _checkingSession = true;

    try {
      final expired = await DailySessionService.isExpired();
      if (!expired) return;

      // Hapus token dan data login lokal yang sudah kedaluwarsa.
      await _authService.clearSession();
      if (!mounted) return;

      // Hapus seluruh halaman lama dan kembali ke Login.
      _navigatorKey.currentState?.pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => const LoginPage()),
        (route) => false,
      );
    } catch (error) {
      debugPrint('Pemeriksaan session harian gagal: $error');
    } finally {
      _checkingSession = false;
    }
  }

  @override
  void dispose() {
    _sessionTimer?.cancel();
    _renderProbe.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: 'DahaDigitalKreasi',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: const AuthGate(),
    );
  }
}

// AUTH GATE
class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  final AuthService _authService = AuthService();
  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _user;

  @override
  void initState() {
    super.initState();
    _checkSession();
  }

  // CEK STATUS LEADER
  static bool _isLeader(Object? value) {
    if (value == true || value == 1) return true;

    final normalized = value?.toString().trim().toLowerCase();
    return normalized == '1' || normalized == 'true';
  }

  // SINKRONISASI DATA USER
  Future<void> _syncUserSession(Map<String, dynamic> user) async {
    final id = user['id']?.toString();
    final name = user['name']?.toString();
    final role = user['role']?.toString().trim().toLowerCase() ?? '';
    final platform = user['platform']?.toString().trim().toLowerCase();

    if (id != null && id.isNotEmpty) {
      await _storage.write(key: 'user_id', value: id);
    }

    if (name != null && name.isNotEmpty) {
      await _storage.write(key: 'username', value: name);
    }

    await _storage.write(key: 'user_role', value: role);

    await _storage.write(
      key: 'user_leader',
      value: _isLeader(user['leader']).toString(),
    );

    // Jangan menggunakan platform lama jika respons tidak valid.
    if (platform == 'meta' || platform == 'marketplace') {
      await _storage.write(key: 'user_platform', value: platform);
    } else {
      await _storage.delete(key: 'user_platform');
    }
  }

  // VALIDASI TOKEN DAN SESSION
  Future<void> _checkSession() async {
    if (!mounted) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    final checkTimer = Stopwatch()..start();
    debugPrint('[StartupCheck] Validasi sesi dimulai');
    try {
      final result = await _authService.checkToken();
      final rawUser = result?['user'];
      debugPrint('[StartupCheck] Validasi sesi selesai: '
          '${checkTimer.elapsedMilliseconds} ms');

      final user = rawUser is Map ? Map<String, dynamic>.from(rawUser) : null;

      if (user != null) {
        final syncTimer = Stopwatch()..start();
        await _syncUserSession(user);
        debugPrint('[StartupCheck] Sinkronisasi data login: '
            '${syncTimer.elapsedMilliseconds} ms');
      }

      if (!mounted) return;

      setState(() {
        _user = user;
        _loading = false;
      });
      debugPrint('[StartupCheck] AuthGate selesai: '
          '${checkTimer.elapsedMilliseconds} ms; '
          'status=${user == null ? 'login' : 'dashboard'}');
    } catch (error) {
      debugPrint('[StartupCheck] AuthGate gagal setelah '
          '${checkTimer.elapsedMilliseconds} ms');
      if (!mounted) return;

      setState(() {
        _error = error.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  // DASHBOARD BERDASARKAN ROLE
  Widget _buildDashboard(Map<String, dynamic> user) {
    final role = user['role']?.toString().trim().toLowerCase() ?? '';
    final leader = _isLeader(user['leader']);
    final platform = user['platform']?.toString().toLowerCase();
    final userId = int.tryParse('${user['id']}');
    // Packing dapat mengakses Chat Klarifikasi sesuai izin backend meskipun
    // nilai platform akunnya bukan 'meta'. CS/pegawai tetap hanya META.
    final enableChatInbox = role == 'packing' ||
        ((role == 'cs' || role == 'pegawai' || role == 'leader_cs') &&
            platform == 'meta');
    Widget withInbox(Widget child) => userId != null && userId > 0 &&
            enableChatInbox
        ? ChatGlobalInbox(userId: userId, child: child)
        : child;

    switch (role) {
      case 'pegawai':
      case 'cs':
        return withInbox(leader ? const LeaderShell() : const CsShell());

      case 'leader_cs':
        return withInbox(const LeaderShell());

      case 'packing':
        return withInbox(const PackingShell());

      case 'supervisor':
      case 'spv':
        return const SupervisorShell();

      default:
        return Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'Role $role belum memiliki dashboard.',
                textAlign: TextAlign.center,
              ),
            ),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    // LOADING
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    // ERROR KONEKSI / API
    if (_error != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.wifi_off_rounded, size: 56),
                const SizedBox(height: 16),
                const Text(
                  'Tidak dapat memeriksa sesi login.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(_error!, textAlign: TextAlign.center),
                const SizedBox(height: 20),
                ElevatedButton(
                  onPressed: _checkSession,
                  child: const Text('Coba Lagi'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // BELUM LOGIN
    if (_user == null) {
      return const LoginPage();
    }

    // SUDAH LOGIN
    return _buildDashboard(_user!);
  }
}
