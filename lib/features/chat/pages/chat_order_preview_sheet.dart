import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../../../core/network/api_client.dart';

/// Ringkasan ringan untuk konteks klarifikasi; hanya memuat ketika panel dibuka.
/// Tidak menampilkan identitas, alamat, atau rincian finansial pelanggan.
class ChatOrderPreviewSheet extends StatefulWidget {
  const ChatOrderPreviewSheet({super.key, required this.noPesanan});
  final String noPesanan;
  @override
  State<ChatOrderPreviewSheet> createState() => _ChatOrderPreviewSheetState();
}

class _ChatOrderPreviewSheetState extends State<ChatOrderPreviewSheet> {
  static const _storage = FlutterSecureStorage();
  Map<String, dynamic>? _detail;
  String? _error;
  bool _loading = true;
  static Map<String, dynamic> _map(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : {};
  static String _text(Object? value) => value?.toString().trim() ?? '';
  static String _first(Map<String, dynamic> data, List<String> fields) {
    for (final field in fields) {
      final value = _text(data[field]);
      if (value.isNotEmpty && value != 'null') return value;
    }
    return '';
  }
  static List<Map<String, dynamic>> _maps(Object? raw) => raw is List
      ? raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList()
      : [];
  @override
  void initState() {
    super.initState();
    _load();
  }
  Future<void> _load() async {
    try {
      final token = await _storage.read(key: 'auth_token');
      if (token == null || token.isEmpty) throw StateError('Sesi login tidak tersedia.');
      final role = (await _storage.read(key: 'user_role') ?? '').toLowerCase();
      final number = Uri.encodeComponent(widget.noPesanan);
      final path = role == 'packing' ? '/packing/detail/$number' : '/pesanan/detail/$number';
      final response = await ApiClient.dio.get<dynamic>(path,
        options: Options(headers: {'Authorization': 'Bearer $token', 'Accept': 'application/json'}));
      final body = _map(response.data);
      if (body['success'] != true || body['data'] is! Map) {
        throw StateError(_first(body, ['message']).isNotEmpty
            ? _first(body, ['message']) : 'Detail pesanan tidak tersedia.');
      }
      if (mounted) {
        setState(() { _detail = _map(body['data']); _loading = false; });
      }
    } on DioException catch (error) {
      if (!mounted) return;
      final code = error.response?.statusCode;
      setState(() {
        _error = code == 403 ? 'Akun ini tidak memiliki akses ke detail pesanan.'
            : code == 404 ? 'Detail pesanan tidak ditemukan.'
            : 'Gagal mengambil detail pesanan (HTTP ${code ?? '-'}).';
        _loading = false;
      });
    } catch (error) {
      if (mounted) setState(() { _error = '$error'; _loading = false; });
    }
  }
  Widget _field(String title, String value, {IconData? icon}) {
    if (value.isEmpty) return const SizedBox.shrink();
    return Padding(padding: const EdgeInsets.only(bottom: 9), child: Row(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (icon != null) ...[Icon(icon, size: 17, color: Colors.blueGrey), const SizedBox(width: 9)],
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontSize: 11, color: Colors.black54)),
          const SizedBox(height: 2),
          SelectableText(value, style: const TextStyle(fontSize: 13)),
        ])),
      ],
    ));
  }
  Widget _section(String title, Widget child) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    decoration: BoxDecoration(color: Theme.of(context).cardColor,
      border: Border.all(color: Theme.of(context).dividerColor.withValues(alpha: .55)),
      borderRadius: BorderRadius.circular(12)),
    padding: const EdgeInsets.all(14),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
      const SizedBox(height: 10), child,
    ]),
  );
  Widget _product(Map<String, dynamic> item, int index) {
    final master = _map(item['produk']);
    final name = _first(master, ['nama_produk', 'namaProduk']);
    final variation = _first(master, ['variasi']);
    final quantity = _first(item, ['jumlah']);
    final sku = _first(item, ['sku']);
    final note = _first(item, ['catatan']);
    final requests = _maps(item['reqfoto']);
    final images = requests.map((entry) => _first(entry, ['foto'])).where((url) {
      final uri = Uri.tryParse(url);
      return uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.hasAuthority;
    }).toList();
    return Padding(padding: const EdgeInsets.only(bottom: 12), child: Row(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(width: 40, height: 40, alignment: Alignment.center,
          decoration: BoxDecoration(color: Theme.of(context).colorScheme.primary.withValues(alpha: .08),
            borderRadius: BorderRadius.circular(10)),
          child: Icon(Icons.inventory_2_outlined, size: 21, color: Theme.of(context).colorScheme.primary)),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name.isEmpty ? (sku.isEmpty ? 'Produk ${index + 1}' : sku) : name,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          if (variation.isNotEmpty) Text(variation,
            style: const TextStyle(fontSize: 12, color: Colors.black54)),
          Text([if (quantity.isNotEmpty) '$quantity pcs', if (sku.isNotEmpty) 'SKU $sku'].join('  •  '),
            style: const TextStyle(fontSize: 12, color: Colors.black54)),
          if (note.isNotEmpty) ...[
            const SizedBox(height: 7),
            _field('Catatan produk', note, icon: Icons.notes_outlined),
          ],
          if (images.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text('Foto request (${images.length})', style: const TextStyle(fontSize: 11, color: Colors.black54)),
            const SizedBox(height: 6),
            SizedBox(height: 62, child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: images.length,
              separatorBuilder: (_, _) => const SizedBox(width: 7),
              itemBuilder: (context, i) => ClipRRect(borderRadius: BorderRadius.circular(8),
                child: Image.network(images[i], width: 62, height: 62, fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Container(width: 62, height: 62,
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    child: const Icon(Icons.broken_image_outlined, size: 20)))),
            )),
          ],
        ])),
      ],
    ));
  }
  @override
  Widget build(BuildContext context) {
    final data = _detail;
    final order = _map(data?['pesanan']);
    final products = _maps(data?['informasiProduk']);
    final status = _first(order, ['status']);
    final resi = _first(order, ['noResi', 'no_resi']);
    final date = _first(order, ['tanggalInput', 'input_at', 'inputAt']);
    final note = _first(order, ['catatanPesanan', 'catatan_pesanan']);
    return SafeArea(top: false, child: FractionallySizedBox(heightFactor: .88,
      child: Column(children: [
        const SizedBox(height: 9),
        Container(width: 42, height: 5,
          decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(6))),
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 8, 6), child: Row(children: [
          const Icon(Icons.receipt_long_outlined, size: 21), const SizedBox(width: 8),
          const Expanded(child: Text('Detail Pesanan',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
          IconButton(tooltip: 'Tutup', onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close)),
        ])),
        const Divider(height: 1),
        if (_loading) const Expanded(child: Center(child: CircularProgressIndicator()))
        else if (_error != null) Expanded(child: Center(child: Padding(
          padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center))))
        else Expanded(child: ListView(padding: const EdgeInsets.all(14), children: [
          _section('Informasi Pesanan', Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _field('Nomor pesanan', widget.noPesanan, icon: Icons.tag_outlined),
            _field('Status', status, icon: Icons.info_outline),
            _field('Tanggal input', date, icon: Icons.calendar_today_outlined),
            _field('Nomor resi', resi, icon: Icons.local_shipping_outlined),
          ])),
          _section('Informasi Produk (${products.length})', products.isEmpty
              ? const Text('Produk belum tersedia untuk akun ini.', style: TextStyle(fontSize: 12))
              : Column(children: [
                  for (var i = 0; i < products.length; i++) ...[
                    _product(products[i], i),
                    if (i != products.length - 1) const Divider(height: 18),
                  ],
                ])),
          if (note.isNotEmpty) _section('Catatan Pesanan',
            _field('Catatan', note, icon: Icons.notes_outlined)),
        ])),
      ])));
  }
}
