import 'package:flutter/material.dart';

import '../../../app/app_theme.dart';
import '../../auth/pages/login_page.dart';
import '../../auth/services/auth_service.dart';
import '../../profile/pages/profile_page.dart';

/// Tampilan awal Supervisor. Belum mengambil atau mengirim data operasional.
/// Hubungkan ke API Laravel setelah endpoint dan aturan deadline tersedia.
class SupervisorShell extends StatefulWidget {
  const SupervisorShell({super.key});

  @override
  State<SupervisorShell> createState() => _SupervisorShellState();
}

class _SupervisorShellState extends State<SupervisorShell> {
  int _selectedIndex = 0;
  bool _isLoggingOut = false;

  static const _items = <BottomNavigationBarItem>[
    BottomNavigationBarItem(
      icon: Icon(Icons.dashboard_outlined),
      activeIcon: Icon(Icons.dashboard),
      label: 'Beranda',
    ),
    BottomNavigationBarItem(
      icon: Icon(Icons.schedule_outlined),
      activeIcon: Icon(Icons.schedule),
      label: 'Deadline',
    ),
    BottomNavigationBarItem(
      icon: Icon(Icons.report_problem_outlined),
      activeIcon: Icon(Icons.report_problem),
      label: 'Terlambat',
    ),
    BottomNavigationBarItem(
      icon: Icon(Icons.inventory_2_outlined),
      activeIcon: Icon(Icons.inventory_2),
      label: 'Stok',
    ),
    BottomNavigationBarItem(
      icon: Icon(Icons.person_outline),
      activeIcon: Icon(Icons.person),
      label: 'Profil',
    ),
  ];

  Future<void> _logout() async {
    if (_isLoggingOut) return;
    setState(() => _isLoggingOut = true);
    try {
      await AuthService().logout();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => const LoginPage()),
        (_) => false,
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.toString().replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _isLoggingOut = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      const _SupervisorOverview(),
      const _SupervisorDeadline(),
      const _SupervisorLateOrders(),
      const _SupervisorStock(),
      ProfilePage(onLogout: _logout),
    ];

    return Scaffold(
      backgroundColor: AppTheme.background,
      body: IndexedStack(index: _selectedIndex, children: pages),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _selectedIndex,
        onTap: (index) => setState(() => _selectedIndex = index),
        type: BottomNavigationBarType.fixed,
        backgroundColor: Colors.white,
        selectedItemColor: AppTheme.primary,
        unselectedItemColor: const Color(0xFF8393A4),
        selectedFontSize: 11,
        unselectedFontSize: 10,
        showSelectedLabels: true,
        showUnselectedLabels: true,
        items: _items,
      ),
    );
  }
}

class _SupervisorPage extends StatelessWidget {
  final String title;
  final String subtitle;
  final List<Widget> children;

  const _SupervisorPage({
    required this.title,
    required this.subtitle,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Container(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 24),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  colors: [Color(0xFF103961), Color(0xFF145B91)],
                ),
                borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(
                    color: Colors.white, fontSize: 23, fontWeight: FontWeight.bold,
                  )),
                  const SizedBox(height: 5),
                  Text(subtitle, style: const TextStyle(
                    color: Color(0xFFD2E5F7), fontSize: 12,
                  )),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.all(16),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                const _ApiNotice(),
                const SizedBox(height: 15),
                ...children,
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

class _ApiNotice extends StatelessWidget {
  const _ApiNotice();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7E9),
        border: Border.all(color: const Color(0xFFF2D7A4)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, color: Color(0xFF9B650F)),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'Menunggu Integrasi API Laravel. Data operasional belum tersedia; tidak ada angka atau status pesanan yang ditampilkan sebagai data nyata.',
              style: TextStyle(fontSize: 12, color: Color(0xFF805510), height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String description;
  final String? trailing;

  const _InfoCard({
    required this.icon,
    required this.title,
    required this.description,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE5EBF2)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFFF0F5F9),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: AppTheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(
                  color: AppTheme.navy, fontWeight: FontWeight.bold, fontSize: 14,
                )),
                const SizedBox(height: 5),
                Text(description, style: const TextStyle(
                  color: Color(0xFF61758A), fontSize: 12, height: 1.4,
                )),
                if (trailing != null) ...[
                  const SizedBox(height: 10),
                  Text(trailing!, style: const TextStyle(
                    color: Color(0xFF8C5F16), fontSize: 11,
                    fontWeight: FontWeight.w600,
                  )),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SupervisorOverview extends StatelessWidget {
  const _SupervisorOverview();

  @override
  Widget build(BuildContext context) {
    return const _SupervisorPage(
      title: 'Dashboard Supervisor',
      subtitle: 'Monitoring operasional Meta dan Marketplace',
      children: [
        _InfoCard(
          icon: Icons.assignment_outlined,
          title: 'Ringkasan Pesanan',
          description: 'Jumlah pesanan aktif, mendekati deadline, dan terlambat akan ditampilkan setelah tersedia API.',
        ),
        _InfoCard(
          icon: Icons.notification_important_outlined,
          title: 'Perlu Tindakan',
          description: 'Pesanan yang perlu dicari dan kendala operasional akan diprioritaskan di sini.',
        ),
        _InfoCard(
          icon: Icons.inventory_outlined,
          title: 'Ringkasan Gudang',
          description: 'Stok menipis, stok habis, serta pesanan yang tertahan karena bahan.',
        ),
      ],
    );
  }
}

class _SupervisorDeadline extends StatelessWidget {
  const _SupervisorDeadline();

  @override
  Widget build(BuildContext context) {
    return const _SupervisorPage(
      title: 'Deadline Pesanan',
      subtitle: 'Monitoring waktu pemrosesan dan scan Packing',
      children: [
        _InfoCard(
          icon: Icons.wb_sunny_outlined,
          title: 'Marketplace — Shift Pagi',
          description: 'Pesanan shift pagi yang belum di-scan Packing pada batas waktu wajib ditindaklanjuti.',
          trailing: 'Batas yang direncanakan: 15.00 WIB',
        ),
        _InfoCard(
          icon: Icons.nights_stay_outlined,
          title: 'Marketplace — Shift Siang',
          description: 'Pesanan shift siang yang belum di-scan Packing pada batas waktu wajib ditindaklanjuti.',
          trailing: 'Batas yang direncanakan: 17.30 WIB',
        ),
        _InfoCard(
          icon: Icons.category_outlined,
          title: 'Pesanan Meta',
          description: 'Deadline akan mengikuti kategori pesanan dan ketentuan operasional yang nanti diberikan backend.',
          trailing: 'Aturan deadline Meta belum ditetapkan',
        ),
        _InfoCard(
          icon: Icons.filter_alt_outlined,
          title: 'Filter Pesanan',
          description: 'Filter tanggal, platform, kategori, dan status deadline baru dapat memfilter daftar setelah API tersedia.',
        ),
      ],
    );
  }
}

class _SupervisorLateOrders extends StatelessWidget {
  const _SupervisorLateOrders();

  @override
  Widget build(BuildContext context) {
    return const _SupervisorPage(
      title: 'Pesanan Terlambat',
      subtitle: 'Tindak lanjut dan catatan Supervisor',
      children: [
        _InfoCard(
          icon: Icons.search_outlined,
          title: 'Daftar Pesanan Perlu Dicari',
          description: 'Pesanan yang melewati deadline dan belum di-scan Packing akan muncul di sini setelah data tersedia.',
        ),
        _InfoCard(
          icon: Icons.edit_note_outlined,
          title: 'Catatan Keterlambatan',
          description: 'Supervisor akan mengisi penyebab keterlambatan dan tindakan yang dilakukan. Penyimpanan menunggu endpoint API.',
        ),
        _InfoCard(
          icon: Icons.history_outlined,
          title: 'Riwayat Penanganan',
          description: 'Aktivitas pencarian, catatan, nama petugas, dan waktu tindakan akan ditampilkan di sini.',
        ),
      ],
    );
  }
}

class _SupervisorStock extends StatelessWidget {
  const _SupervisorStock();

  @override
  Widget build(BuildContext context) {
    return const _SupervisorPage(
      title: 'Stok Gudang',
      subtitle: 'Pemantauan bahan dan kendala persediaan',
      children: [
        _InfoCard(
          icon: Icons.inventory_2_outlined,
          title: 'Stok Tersedia',
          description: 'Jumlah stok akan diambil dari API gudang, bukan data contoh.',
        ),
        _InfoCard(
          icon: Icons.warning_amber_outlined,
          title: 'Stok Menipis / Habis',
          description: 'Daftar bahan yang membutuhkan perhatian Supervisor.',
        ),
        _InfoCard(
          icon: Icons.swap_horiz_outlined,
          title: 'Mutasi Stok',
          description: 'Riwayat stok masuk dan keluar beserta petugas terkait.',
        ),
        _InfoCard(
          icon: Icons.local_shipping_outlined,
          title: 'Pesanan Tertahan',
          description: 'Pesanan yang mengalami kendala produksi karena stok belum tersedia.',
        ),
      ],
    );
  }
}
