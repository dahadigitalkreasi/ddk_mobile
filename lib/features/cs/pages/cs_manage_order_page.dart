import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

import '../../../app/app_theme.dart';
import '../../../core/network/api_client.dart';
import '../models/mengantar_shipping.dart';
import '../services/mengantar_service.dart';
import '../widgets/mengantar_address_picker.dart';

class CsManageOrderPage extends StatefulWidget {
  final String noPesanan;
  const CsManageOrderPage({super.key, required this.noPesanan});

  @override
  State<CsManageOrderPage> createState() => _CsManageOrderPageState();
}

class _CsManageOrderPageState extends State<CsManageOrderPage> {
  final _storage = const FlutterSecureStorage();
  final _form = GlobalKey<FormState>();
  final _nama = TextEditingController();
  final _phone = TextEditingController();
  final _alamat = TextEditingController();
  final _notes = TextEditingController();
  final _tanggal = TextEditingController();
  final _chatMasuk = TextEditingController();
  final _alasanHapus = TextEditingController();
  final _provinsi = TextEditingController();
  final _kabupaten = TextEditingController();
  final _kecamatan = TextEditingController();
  final _desa = TextEditingController();

  Map<String, dynamic>? _raw;
  bool _loading = true;
  bool _saving = false;
  String? _error;
  String? _dateNotice;
  XFile? _proof;

  final _cod = TextEditingController();
  final _nonCod = TextEditingController();
  final _dp = TextEditingController();
  final _por = TextEditingController();
  final _weight = TextEditingController(text: '1');
  String _method = '';
  bool _paymentChanged = false;
  String _zip = '';
  String _courier = '';
  MengantarAddress? _newAddress;
  MengantarCourier? _selectedRate;
  List<MengantarCourier> _rates = [];
  bool _ratesLoading = false;
  String? _rateError;
  CancelToken? _rateCancel;

  bool get _needsCod => _method == 'cod' || _method == 'dp';
  bool get _originalNeedsCod => ['cod', 'dp'].contains(_str(_payment['jenis_transaksi']).toLowerCase());
  int _amount(TextEditingController c) => int.tryParse(c.text.trim()) ?? 0;
  int get _codValue => _needsCod ? _amount(_cod) : 0;
  int get _nonCodValue => _method == 'non-cod' ? _amount(_nonCod) : 0;
  int get _dpValue => ['dp', 'por'].contains(_method) ? _amount(_dp) : 0;
  int get _porValue => _method == 'por' ? _amount(_por) : 0;
  int get _newTotal => _codValue + _nonCodValue + _dpValue + _porValue;
  int get _newAdmin => (_codValue * 0.0333).round();
  dynamic get _displayTotal => _paymentChanged ? _newTotal : _order['totalHarga'] ?? _order['total_harga'];
  dynamic get _displayAdmin => _paymentChanged ? _newAdmin : _order['totalAdmin'] ?? _order['total_admin'];
  bool get _hasProof => _firstText(_payment, ['nama_file', 'bukti_bayar']).isNotEmpty;

  Map<String, dynamic> _map(dynamic v) =>
      v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  String _str(dynamic v) => v == null ? '' : '$v';
  bool _yes(dynamic v) => v == true || v == 1 || v == '1';
  Map<String, dynamic> get _order => _map(_raw?['pesanan']);
  Map<String, dynamic> get _payment {
    final list = _raw?['pembayaran'];
    if (list is Map) return _map(list);
    return list is List && list.isNotEmpty
        ? _map(list.first)
        : <String, dynamic>{};
  }

  bool get _approval => _yes(_order['pengajuan_resi_meta']);
  String get _resi => _str(_order['noResi'] ?? _order['no_resi']).trim();

  // API memproses edit berdasarkan pengajuan_resi_meta. Nomor resi harus
  // konsisten dengan status ini agar edit tidak tersimpan langsung.
  bool get _statusTidakSinkron =>
      !_order.containsKey('pengajuan_resi_meta') ||
      !(_order.containsKey('noResi') || _order.containsKey('no_resi')) ||
      (_resi.isNotEmpty != _approval);

  String get _pesanStatusTidakSinkron =>
      'Pesanan ini memiliki status pengiriman yang perlu diperiksa. '
      'Hubungi Admin Logistik sebelum mengubah atau menghapus pesanan.';
  bool get _deleteDirect => !_approval && _resi.isEmpty;
  bool get _deleteRequest => _approval && _resi.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _rateCancel?.cancel();
    for (final c in [
      _cod, _nonCod, _dp, _por, _weight,
      _nama,
      _phone,
      _alamat,
      _notes,
      _tanggal,
      _chatMasuk,
      _alasanHapus,
      _provinsi,
      _kabupaten,
      _kecamatan,
      _desa,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<String> _token() async {
    final token = await _storage.read(key: 'auth_token');
    if (token == null || token.isEmpty) {
      throw StateError('Sesi login tidak ditemukan. Silakan login kembali.');
    }
    return token;
  }

  Options _options(String token) => Options(
    headers: {'Authorization': 'Bearer $token', 'Accept': 'application/json'},
  );

  // Ubah pesan teknis dari server menjadi bahasa yang mudah dipahami CS.
  String _pesanPengguna(String raw) {
    final pesan = raw.trim();
    final lower = pesan.toLowerCase();
    if (pesan.isEmpty) return 'Terjadi kendala. Silakan coba lagi.';
    if (lower.contains('file tidak ditemukan') ||
        lower.contains('file not found') ||
        lower.contains('no such file')) {
      return 'Berkas pesanan tidak ditemukan di penyimpanan. '
          'Hubungi Admin Logistik untuk memeriksa berkas pesanan.';
    }
    if (lower.contains('total_hpp') ||
        lower.contains('total hpp') ||
        lower.contains('total_harga') ||
        lower.contains('total harga') ||
        lower.contains('total_admin') ||
        lower.contains('total admin')) {
      return 'Data biaya pesanan belum sesuai. Hubungi Admin Logistik.';
    }
    if (lower.contains('tanggal_order') || lower.contains('tanggal order')) {
      return 'Periksa kembali tanggal dan waktu pesanan.';
    }
    if (lower.contains('chat_masuk_at') || lower.contains('chat masuk')) {
      return 'Periksa kembali tanggal dan waktu chat masuk.';
    }
    if (lower.contains('phone') || lower.contains('nomor telepon')) {
      return 'Nomor WhatsApp belum sesuai. Gunakan format 628xxxxxxxxxx.';
    }
    if (lower.contains('nama_pembeli') || lower.contains('nama pembeli')) {
      return 'Nama pembeli wajib diisi dengan benar.';
    }
    if (lower.contains('alamat') ||
        lower.contains('provinsi') ||
        lower.contains('kabupaten') ||
        lower.contains('kecamatan') ||
        lower.contains('desa')) {
      return 'Periksa kembali alamat dan wilayah pengiriman.';
    }
    if (lower.contains('bukti_bayar') || lower.contains('bukti bayar')) {
      return 'Bukti pembayaran tidak dapat diproses. Periksa berkas yang dipilih.';
    }
    if (lower.contains('required') || lower.contains('wajib')) {
      return 'Ada informasi wajib yang belum lengkap. Periksa kembali formulir.';
    }
    if (lower.contains('permission') ||
        lower.contains('forbidden') ||
        lower.contains('unauthorized') ||
        lower.contains('akses ditolak')) {
      return 'Akun ini belum memiliki izin untuk melakukan tindakan tersebut.';
    }
    if (lower.contains('not found') || lower.contains('tidak ditemukan')) {
      return 'Data pesanan tidak ditemukan. Muat ulang daftar pesanan.';
    }
    // Jangan meneruskan nama field, kode server, atau pesan internal.
    return 'Permintaan belum berhasil diproses. Silakan coba lagi atau '
        'hubungi Admin Logistik jika masalah berlanjut.';
  }

  String _apiError(Object e) {
    if (e is DioException) {
      final status = e.response?.statusCode;
      if (status == 401) {
        return 'Sesi login sudah berakhir. Silakan masuk kembali.';
      }
      if (status == 403) {
        return 'Akun ini tidak memiliki izin untuk mengubah pesanan.';
      }
      if (status == 404) {
        return 'Pesanan atau berkas terkait tidak ditemukan. Coba muat ulang.';
      }
      final data = e.response?.data;
      if (data is Map) {
        final errors = data['errors'];
        if (errors is Map && errors.isNotEmpty) {
          final key = errors.keys.first.toString();
          final val = errors.values.first;
          final value = val is List && val.isNotEmpty
              ? val.first.toString()
              : val.toString();
          return _pesanPengguna('$key $value');
        }
        if (data['message'] != null) {
          return _pesanPengguna(data['message'].toString());
        }
      }
      if (status == 422) {
        return 'Ada informasi yang belum sesuai. Periksa kembali formulir.';
      }
      if (status != null && status >= 500) {
        return 'Layanan sedang mengalami kendala. Silakan coba lagi nanti.';
      }
      return 'Koneksi ke layanan terganggu. Periksa internet lalu coba lagi.';
    }
    if (e is FormatException) return _pesanPengguna(e.message);
    if (e is StateError) return _pesanPengguna(e.message);
    return 'Terjadi kendala. Silakan coba lagi.';
  }

  String _firstText(Map<String, dynamic> m, List<String> keys) {
    for (final key in keys) {
      final value = _str(m[key]).trim();
      if (value.isNotEmpty && value != 'null') return value;
    }
    return '';
  }

  String _dateText(String raw) {
    if (raw.isEmpty) return '';
    final dt = DateTime.tryParse(raw.replaceFirst(' ', 'T'));
    if (dt == null) return raw;
    String two(int n) => n.toString().padLeft(2, '0');
    // Timestamp API bisa UTC. Untuk tanggal dengan suffix Z konversi ke WIB
    // sesuai timezone perangkat; tanpa suffix, jangan lakukan konversi.
    final local = raw.endsWith('Z') || RegExp(r'[+-]\d\d:\d\d$').hasMatch(raw)
        ? dt.toLocal()
        : dt;
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }

  String _amountText(dynamic value) {
    final n = num.tryParse(_str(value));
    if (n == null || !n.isFinite || n < 0) return '';
    return n == n.roundToDouble() ? n.toInt().toString() : n.toString();
  }

  Future<void> _chooseAddress() async {
    if (_saving || _approval || _statusTidakSinkron) return;
    final selected = await showModalBottomSheet<MengantarAddress>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (_) => MengantarAddressPicker(token: _token),
    );
    if (!mounted || selected == null) return;
    setState(() {
      _newAddress = selected;
      _provinsi.text = selected.province;
      _kabupaten.text = selected.city;
      _kecamatan.text = selected.district;
      _desa.text = selected.village;
      _zip = selected.zip;
      _selectedRate = null;
      _rates = [];
    });
    await _loadRates();
  }

  void _resetAddress() {
    _rateCancel?.cancel();
    final address = _map(_map(_raw?['informasiPembeli'])['address']);
    setState(() {
      _newAddress = null;
      _selectedRate = null;
      _rates = [];
      _rateError = null;
      _ratesLoading = false;
      _provinsi.text = _firstText(address, ['provinsi']);
      _kabupaten.text = _firstText(address, ['kabupatenKota', 'kabupaten_kota']);
      _kecamatan.text = _firstText(address, ['kecamatan']);
      _desa.text = _firstText(address, ['desa']);
      _zip = _firstText(address, ['kodePos', 'kodepos', 'ZIP_CODE']);
    });
  }

  Future<void> _loadRates() async {
    final address = _newAddress;
    if (address == null || _saving || _approval) return;
    final weight = double.tryParse(_weight.text.trim().replaceAll(',', '.'));
    _rateCancel?.cancel();
    if (weight == null || !weight.isFinite || weight < .01) {
      setState(() { _ratesLoading = false; _selectedRate = null; _rates = []; _rateError = 'Berat minimal 0,01 kg.'; });
      return;
    }
    final cancel = CancelToken();
    _rateCancel = cancel;
    setState(() { _ratesLoading = true; _selectedRate = null; _rates = []; _rateError = null; });
    try {
      final result = await const MengantarService().rates(address.id, weight, await _token(), cancel);
      if (!mounted || cancel.isCancelled || _rateCancel != cancel) return;
      const priority = ['spx', 'JT', 'JNE', 'pos'];
      int rank(String code) { final index = priority.indexOf(code); return index < 0 ? priority.length : index; }
      result.sort((a,b) { final r = rank(a.code).compareTo(rank(b.code)); return r != 0 ? r : (a.special ?? 0).compareTo(b.special ?? 0); });
      setState(() { _rates = result; _ratesLoading = false; });
    } catch (_) {
      if (!mounted || cancel.isCancelled || _rateCancel != cancel) return;
      setState(() { _ratesLoading = false; _rateError = 'Gagal mengambil ekspedisi. Coba lagi.'; });
    }
  }

  void _changeMethod(String? method) {
    if (method == null || method == _method || _saving) return;
    if (_approval && ['cod', 'dp'].contains(method) && !_originalNeedsCod) {
      _toast('Perubahan ke COD memerlukan pemeriksaan ekspedisi oleh Admin Logistik.');
      return;
    }
    setState(() {
      _method = method;
      _paymentChanged = true;
      final address = _newAddress;
      if (address != null && _selectedRate?.supports(address, cod: _needsCod) != true) {
        _selectedRate = null;
      }
    });
  }

  Widget _amountField(String label, TextEditingController c) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      controller: c,
      enabled: !_saving,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
      decoration: InputDecoration(
        labelText: label, prefixText: 'Rp ',
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
      ),
      onChanged: (_) => setState(() => _paymentChanged = true),
      validator: (v) {
        final n = int.tryParse(v?.trim() ?? '');
        return n == null || n < 0 ? 'Isi nominal rupiah yang valid' : null;
      },
    ),
  );

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _dateNotice = null;
    });
    try {
      final token = await _token();
      final res = await ApiClient.dio.get<dynamic>(
        '/pesanan/edit/${Uri.encodeComponent(widget.noPesanan)}',
        options: _options(token),
      );
      final body = _map(res.data);
      if (body['success'] != true || body['data'] is! Map) {
        throw const FormatException('Data pesanan tidak dapat ditampilkan.');
      }
      final raw = _map(body['data']);
      final order = _map(raw['pesanan']);
      final buyer = _map(raw['informasiPembeli']);
      final address = _map(buyer['address']);
      if (!mounted) return;
      _raw = raw;
      _method = _str(_payment['jenis_transaksi']).toLowerCase();
      _cod.text = _amountText(_payment['cod'] ?? 0);
      _nonCod.text = _amountText(_payment['non_cod'] ?? 0);
      _dp.text = _amountText(_payment['dp'] ?? 0);
      _por.text = _amountText(_payment['por'] ?? 0);
      _paymentChanged = false;
      _newAddress = null;
      _selectedRate = null;
      _rates = [];
      _zip = _firstText(address, ['kodePos', 'kodepos', 'ZIP_CODE']);
      _courier = _firstText(order, ['ekspedisi', 'kurir']);
      _nama.text = _firstText(buyer, ['namaPembeli', 'nama_pembeli']);
      _phone.text = _firstText(buyer, ['phone']);
      _alamat.text = _firstText(address, ['alamatLengkap', 'alamat_lengkap']);
      _notes.text = _firstText(order, ['catatanPesanan', 'notes']);
      _chatMasuk.text = _dateText(
        _firstText(order, ['chatMasuk', 'chat_masuk_at']),
      );
      _provinsi.text = _firstText(address, ['provinsi']);
      _kabupaten.text = _firstText(address, [
        'kabupatenKota',
        'kabupaten_kota',
      ]);
      _kecamatan.text = _firstText(address, ['kecamatan']);
      _desa.text = _firstText(address, ['desa']);
      // Untuk alur CS ini, Tanggal Order menggunakan Tanggal Input.
      // Gunakan sumber yang sama dengan Daftar dan Detail Pesanan.
      var originalDate = _firstText(order, [
        'tanggalInput',
        'tanggal_input',
        'input_at',
        'tanggalOrder',
        'tanggal_order',
        'tanggal',
      ]);
      if (originalDate.isEmpty) {
        // Cadangan ketika endpoint Edit belum menyertakan tanggal input.
        // Endpoint Detail biasanya memiliki pesanan.tanggalInput.
        try {
          final detailResponse = await ApiClient.dio.get<dynamic>(
            '/pesanan/detail/${Uri.encodeComponent(widget.noPesanan)}',
            options: _options(token),
          );
          final detailData = _map(_map(detailResponse.data)['data']);
          final detailOrder = _map(detailData['pesanan']);
          originalDate = _firstText(detailOrder, [
            'tanggalInput',
            'tanggal_input',
            'input_at',
            'tanggalOrder',
            'tanggal_order',
            'tanggal',
          ]);
        } catch (_) {
          // Tetap izinkan pengguna memilih tanggal jika data belum ada.
        }
      }
      _tanggal.text = _dateText(originalDate);
      if (_tanggal.text.isEmpty) {
        _dateNotice =
            'Tanggal input pesanan belum tersedia. '
            'Pilih tanggal dan waktu yang benar sebelum menyimpan.';
      }
      if (!mounted) return;
      setState(() => _loading = false);

    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _apiError(e);
        _loading = false;
      });
    }
  }

  Future<void> _chooseDateTime(
    TextEditingController controller, {
    bool isOrderDate = false,
  }) async {
    final parsed = DateTime.tryParse(
      controller.text.trim().replaceFirst(' ', 'T'),
    );
    final now = DateTime.now();
    final initial = parsed == null || parsed.isAfter(now) ? now : parsed;

    final day = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: now,
    );
    if (day == null || !mounted) return;

    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null || !mounted) return;

    final selected = DateTime(
      day.year,
      day.month,
      day.day,
      time.hour,
      time.minute,
    );
    if (selected.isAfter(DateTime.now())) {
      _toast('Tanggal dan waktu tidak boleh di masa depan.');
      return;
    }

    String two(int n) => n.toString().padLeft(2, '0');
    setState(() {
      controller.text =
          '${selected.year}-${two(selected.month)}-${two(selected.day)} '
          '${two(selected.hour)}:${two(selected.minute)}:00';
      if (isOrderDate) _dateNotice = null;
    });
  }

  Future<void> _chooseDate() => _chooseDateTime(_tanggal, isOrderDate: true);

  Future<void> _chooseChatDate() => _chooseDateTime(_chatMasuk);

  Future<void> _pickProof() async {
    try {
      final result = await FilePicker.pickFiles(type: FileType.custom,
        allowedExtensions: ['jpg', 'jpeg', 'png', 'pdf']);
      final path = result.isEmpty ? null : result.first.path;
      if (path == null || !mounted) return;
      final file = XFile(path);
      final ext = file.name.split('.').last.toLowerCase();
      if (!['jpg', 'jpeg', 'png', 'pdf'].contains(ext) || await file.length() > 5 * 1024 * 1024) {
        _toast('Bukti pembayaran harus JPG/PNG/PDF maksimal 5 MB.');
        return;
      }
      if (mounted) setState(() => _proof = file);
    } catch (_) { _toast('Bukti pembayaran tidak dapat dipilih.'); }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  String? _required(String? v) =>
      v == null || v.trim().isEmpty ? 'Wajib diisi' : null;

  // Laravel memvalidasi total_hpp, total_harga, total_admin sebagai integer.
  // Jangan kirim '9000.0' atau '9000.00'.
  String _integerAmount(dynamic value, String field) {
    final parsed = num.tryParse(_str(value));
    if (parsed == null ||
        !parsed.isFinite ||
        parsed < 0 ||
        parsed != parsed.roundToDouble()) {
      throw const FormatException('Data biaya pesanan belum sesuai.');
    }
    return parsed.toInt().toString();
  }

  String _numericAmount(dynamic value) =>
      (num.tryParse(_str(value)) ?? 0).toString();

  // Cek ulang sebelum perubahan dikirim, untuk menghindari memakai status
  // resi yang berubah sejak halaman dibuka.
  Future<bool> _periksaStatusTerbaru() async {
    final response = await ApiClient.dio.get<dynamic>(
      '/pesanan/edit/${Uri.encodeComponent(widget.noPesanan)}',
      options: _options(await _token()),
    );
    final body = _map(response.data);
    if (body['success'] != true || body['data'] is! Map) {
      throw const FormatException('Data pesanan tidak dapat diperiksa.');
    }
    final terbaru = _map(_map(body['data'])['pesanan']);
    final hasFlag = terbaru.containsKey('pengajuan_resi_meta');
    final hasResi =
        terbaru.containsKey('noResi') || terbaru.containsKey('no_resi');
    final flag = _yes(terbaru['pengajuan_resi_meta']);
    final resi = _str(terbaru['noResi'] ?? terbaru['no_resi']).trim();
    if (!hasFlag || !hasResi || (resi.isNotEmpty != flag)) {
      _toast(_pesanStatusTidakSinkron);
      return false;
    }
    if (flag != _approval || resi != _resi) {
      _toast(
        'Status pengiriman pesanan sudah berubah. '
        'Buka kembali pesanan untuk melihat informasi terbaru.',
      );
      return false;
    }
    return true;
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_statusTidakSinkron) {
      _toast(_pesanStatusTidakSinkron);
      return;
    }
    if (!(_form.currentState?.validate() ?? false)) return;
    final date = DateTime.tryParse(_tanggal.text.replaceFirst(' ', 'T'));
    if (date == null || date.isAfter(DateTime.now())) {
      _toast('Tanggal order tidak valid.');
      return;
    }
    final chatRaw = _chatMasuk.text.trim();
    if (chatRaw.isNotEmpty) {
      final chat = DateTime.tryParse(chatRaw.replaceFirst(' ', 'T'));
      if (chat == null || chat.isAfter(DateTime.now())) {
        _toast('Tanggal chat masuk tidak valid.');
        return;
      }
    }
    if (!RegExp(r'^628\d{7,12}$').hasMatch(_phone.text.trim())) {
      _toast('WhatsApp harus berawalan 628 dan hanya berisi angka.');
      return;
    }
    if (_provinsi.text.isEmpty ||
        _kabupaten.text.isEmpty ||
        _kecamatan.text.isEmpty) {
      _toast('Pilih Provinsi, Kabupaten/Kota, dan Kecamatan.');
      return;
    }
    if (_raw == null || _payment.isEmpty) {
      _toast('Data pesanan atau pembayaran lama tidak ditemukan.');
      return;
    }
    final o = _order;
    final hpp = o['totalHpp'] ?? o['total_hpp'];
    final price = _displayTotal;
    final admin = _displayAdmin;
    if (!['cod', 'non-cod', 'dp', 'por'].contains(_method)) {
      _toast('Pilih metode pembayaran yang valid.'); return;
    }
    if (_paymentChanged && (_newTotal <= 0 || (_method == 'cod' && _codValue <= 0) ||
        (_method == 'non-cod' && _nonCodValue <= 0) ||
        (_method == 'dp' && (_dpValue <= 0 || _codValue <= 0)) ||
        (_method == 'por' && _porValue <= 0))) {
      _toast('Periksa nominal pembayaran.'); return;
    }
    if (_paymentChanged && (_method == 'non-cod' || _method == 'dp' || (_method == 'por' && _dpValue > 0)) && !_hasProof && _proof == null) {
      _toast('Tambahkan bukti pembayaran terlebih dahulu.'); return;
    }
    final address = _newAddress;
    if (_needsCod && !_originalNeedsCod && address == null) {
      _toast('Pilih ulang wilayah dan ekspedisi yang mendukung COD.'); return;
    }
    if (address != null && (_ratesLoading || _selectedRate?.supports(address, cod: _needsCod) != true)) {
      _toast('Pilih ekspedisi yang mendukung wilayah dan pembayaran.'); return;
    }
    if (hpp == null || price == null || admin == null) {
      _toast('Rincian biaya pesanan belum lengkap. Hubungi Admin Logistik.');
      return;
    }
    setState(() => _saving = true);
    try {
      final oldTotal = num.tryParse(_str(o['totalHarga'] ?? o['total_harga']));
      if (_paymentChanged && oldTotal != _newTotal) {
        if (!mounted) return;
        final confirm = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
          title: const Text('Konfirmasi perubahan total'),
          content: Text('Total berubah dari ${_money(oldTotal)} menjadi ${_money(_newTotal)}. Harga per produk tidak berubah melalui API edit. Lanjutkan?'),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Lanjutkan'))],
        ));
        if (confirm != true || !mounted) return;
      }
      if (!await _periksaStatusTerbaru()) return;
      final payload = <String, dynamic>{
        '_method': 'PATCH',
        'no_pesanan': widget.noPesanan,
        'tanggal_order': _tanggal.text.trim(),
        'nama_pembeli': _nama.text.trim(),
        'total_hpp': _integerAmount(hpp, 'total_hpp'),
        'total_harga': _integerAmount(price, 'total_harga'),
        'total_admin': _integerAmount(admin, 'total_admin'),
        'notes': _notes.text.trim(),
        if (chatRaw.isNotEmpty) 'chat_masuk_at': chatRaw,
        'provinsi': _provinsi.text,
        'kabupaten_kota': _kabupaten.text,
        'kecamatan': _kecamatan.text,
        if (_desa.text.isNotEmpty) 'desa': _desa.text,
        'alamat_lengkap': _alamat.text.trim(),
        'phone': _phone.text.trim(),
        if (address != null) ...{
          'id_alamat_mengantar': address.id,
          'kodepos': address.zip,
          'kurir': _selectedRate!.code,
        },
        'jenis_transaksi': _method,
        'cod': _paymentChanged ? _codValue : _numericAmount(_payment['cod']),
        'non_cod': _paymentChanged ? _nonCodValue : _numericAmount(_payment['non_cod']),
        'dp': _paymentChanged ? _dpValue : _numericAmount(_payment['dp']),
        'por': _paymentChanged ? _porValue : _numericAmount(_payment['por']),
        if (_proof != null)
          'bukti_bayar': await MultipartFile.fromFile(
            _proof!.path,
            filename: _proof!.name,
          ),
      };
      final r = await ApiClient.dio.post<dynamic>(
        '/pesanan/update',
        data: FormData.fromMap(payload),
        options: _options(await _token()),
      );
      final body = _map(r.data);
      final nested = _map(body['data']);
      if (body['success'] != true || nested['success'] == false) {
        throw StateError(
          _firstText(nested, ['message']).isNotEmpty
              ? _str(nested['message'])
              : _str(body['message']),
        );
      }
      if (!mounted) return;
      _toast(
        _approval
            ? 'Pengajuan perubahan berhasil dikirim. Menunggu persetujuan Admin Logistik.'
            : 'Perubahan pesanan berhasil disimpan.',
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      _toast('Gagal menyimpan: ${_apiError(e)}');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    if (_saving || _raw == null) return;
    if (_statusTidakSinkron || (!_deleteDirect && !_deleteRequest)) {
      _toast(_pesanStatusTidakSinkron);
      return;
    }
    _alasanHapus.clear();
    final requested = _deleteRequest;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          requested ? 'Ajukan hapus pesanan?' : 'Hapus pesanan permanen?',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              requested
                  ? 'Pesanan ${widget.noPesanan} tidak langsung dihapus dan perlu persetujuan Admin Logistik.'
                  : 'Pesanan ${widget.noPesanan} beserta data terkait akan dihapus. Tidak bisa dibatalkan.',
            ),
            if (requested) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _alasanHapus,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Alasan penghapusan (wajib)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () {
              if (requested && _alasanHapus.text.trim().isEmpty) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Alasan wajib diisi.')),
                );
                return;
              }
              Navigator.pop(ctx, true);
            },
            child: Text(requested ? 'Kirim Pengajuan' : 'Ya, Hapus'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _saving = true);
    try {
      if (!await _periksaStatusTerbaru()) return;
      final res = await ApiClient.dio.delete<dynamic>(
        '/pesanan/delete/${Uri.encodeComponent(widget.noPesanan)}',
        data: {'keterangan': requested ? _alasanHapus.text.trim() : ''},
        options: _options(await _token()),
      );
      final result = _map(res.data);
      if (result['success'] != true) throw StateError(_str(result['message']));
      if (!mounted) return;
      _toast(
        requested
            ? 'Pengajuan penghapusan berhasil dikirim ke Admin Logistik.'
            : 'Pesanan berhasil dihapus.',
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      _toast('Gagal menghapus: ${_apiError(e)}');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _money(dynamic v) {
    final n = num.tryParse(_str(v)) ?? 0;
    return 'Rp${n.toStringAsFixed(0).replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+(?!\d))'), (m) => '${m[1]}.')}';
  }

  Widget _section(String title, IconData icon, List<Widget> children) => Card(
    elevation: 0,
    color: Colors.white,
    margin: const EdgeInsets.only(bottom: 14),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(17),
      side: const BorderSide(color: Color(0xFFE3EBF3)),
    ),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: AppTheme.navy, size: 21),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                    color: AppTheme.navy,
                  ),
                ),
              ),
            ],
          ),
          const Divider(height: 24),
          ...children,
        ],
      ),
    ),
  );

  Widget _field(
    String title,
    TextEditingController controller, {
    bool required = true,
    int lines = 1,
    bool readOnly = false,
    VoidCallback? onTap,
    IconData? icon,
    TextInputType? keyboard,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 13),
    child: TextFormField(
      enabled: !_saving,
      controller: controller,
      readOnly: readOnly,
      onTap: onTap,
      maxLines: lines,
      keyboardType: keyboard,
      validator: required ? _required : null,
      decoration: InputDecoration(
        labelText: title,
        prefixIcon: icon == null ? null : Icon(icon, size: 20),
        suffixIcon: readOnly && onTap != null
            ? const Icon(Icons.calendar_month_outlined)
            : null,
        filled: true,
        fillColor: readOnly && onTap == null
            ? const Color(0xFFF2F5F8)
            : Colors.white,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 13,
          vertical: 14,
        ),
      ),
    ),
  );

  Widget _readonly(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 120,
          child: Text(
            label,
            style: const TextStyle(fontSize: 12, color: Color(0xFF60758A)),
          ),
        ),
        Expanded(
          child: Text(
            value.trim().isEmpty ? '-' : value,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    ),
  );

  Widget _notice(String message, {bool warning = false}) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: warning ? const Color(0xFFFFF5E8) : const Color(0xFFF0F5FA),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(Icons.info_outline,
          size: 18, color: warning ? const Color(0xFF985B14) : AppTheme.primary),
      const SizedBox(width: 8),
      Expanded(child: Text(message, style: TextStyle(fontSize: 12, height: 1.4,
          color: warning ? const Color(0xFF985B14) : AppTheme.navy))),
    ]),
  );

  Widget _shippingFields() {
    final address = _newAddress;
    final supported = address == null ? <MengantarCourier>[] : _rates.where((r) => r.supports(address, cod: _needsCod)).toList();
    final region = [_desa.text, _kecamatan.text, _kabupaten.text, _provinsi.text]
        .where((part) => part.trim().isNotEmpty).join(', ');
    final courier = _selectedRate?.name ?? MengantarCourier.names[_courier] ?? _courier;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: const Color(0xFFF3F6FA), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Wilayah pengiriman', style: TextStyle(fontSize: 12, color: Color(0xFF60758A))),
          const SizedBox(height: 5),
          Text(region.isEmpty ? 'Wilayah belum tersedia' : region, style: const TextStyle(fontWeight: FontWeight.w600, height: 1.4)),
          const SizedBox(height: 9),
          _readonly('Kode pos', _zip),
          _readonly(address != null && _selectedRate == null ? 'Kurir sebelumnya' : 'Ekspedisi', courier),
        ]),
      ),
      const SizedBox(height: 10),
      if (_approval)
        _notice('Wilayah dan ekspedisi terkunci setelah pengajuan resi.', warning: true)
      else
        OutlinedButton.icon(onPressed: _saving || _statusTidakSinkron ? null : _chooseAddress,
          icon: const Icon(Icons.search), label: const Text('Ubah wilayah / ekspedisi'),
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44))),
      if (address != null) ...[
        const SizedBox(height: 12),
        Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Expanded(child: TextFormField(controller: _weight, enabled: !_saving,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Berat (kg)', border: OutlineInputBorder()),
            onChanged: (_) { _rateCancel?.cancel(); setState(() { _ratesLoading = false; _selectedRate = null; _rates = []; _rateError = null; }); })),
          const SizedBox(width: 8),
          OutlinedButton(onPressed: _saving || _ratesLoading ? null : _loadRates, child: const Text('Cek ongkir')),
        ]),
        const SizedBox(height: 10),
        if (_ratesLoading) const LinearProgressIndicator(),
        if (_rateError != null) _notice(_rateError!, warning: true),
        if (!_ratesLoading && supported.isEmpty && _rateError == null)
          _notice('Belum ada ekspedisi yang terverifikasi. Cek ongkir atau metode pembayaran.'),
        for (final rate in supported) ...[
          Padding(padding: const EdgeInsets.only(bottom: 8), child: Material(
            color: _selectedRate?.code == rate.code ? const Color(0xFFEAF3FC) : Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: _selectedRate?.code == rate.code ? AppTheme.primary : const Color(0xFFDCE5EF))),
            child: InkWell(borderRadius: BorderRadius.circular(12),
              onTap: _saving ? null : () => setState(() => _selectedRate = rate),
              child: Padding(padding: const EdgeInsets.all(12), child: Row(children: [
                Icon(_selectedRate?.code == rate.code ? Icons.check_circle : Icons.radio_button_unchecked, color: AppTheme.primary, size: 20),
                const SizedBox(width: 10),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(rate.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(rate.eta, style: const TextStyle(fontSize: 11, color: Color(0xFF60758A))),
                ])),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  if (rate.normal != null && rate.normal != rate.special)
                    Text(_money(rate.normal), style: const TextStyle(fontSize: 11, decoration: TextDecoration.lineThrough, color: Colors.black54)),
                  Text(_money(rate.special), style: const TextStyle(fontWeight: FontWeight.w700, color: AppTheme.navy)),
                ]),
              ])),
            ),
          )),
        ],
        TextButton(onPressed: _saving ? null : _resetAddress, child: const Text('Batalkan perubahan wilayah / kurir')),
        _notice('Ongkir merupakan estimasi saat ini dan tidak menambah total pembayaran.'),
      ],
      const SizedBox(height: 12),
    ]);
  }

  Widget _paymentFields(Map<String, dynamic> o) {
    const methods = {'cod': 'COD', 'non-cod': 'NON COD', 'dp': 'DP', 'por': 'POR'};
    const descriptions = {'cod': 'Bayar saat barang diterima.', 'non-cod': 'Transfer penuh.', 'dp': 'Uang muka + sisa COD.', 'por': 'Uang muka + sisa transfer setelah barang siap.'};
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('Metode pembayaran', style: TextStyle(fontSize: 12, color: Color(0xFF60758A))),
      const SizedBox(height: 8),
      LayoutBuilder(builder: (context, constraints) {
        final width = (constraints.maxWidth - 8) / 2;
        return Wrap(spacing: 8, runSpacing: 8, children: [
          for (final entry in methods.entries)
            SizedBox(width: width, child: ChoiceChip(
              label: Center(child: Text(entry.value)),
              selected: _method == entry.key,
              selectedColor: const Color(0xFFDCEAF8),
              labelStyle: TextStyle(fontWeight: _method == entry.key ? FontWeight.w700 : FontWeight.w500, color: AppTheme.navy),
              onSelected: _saving ? null : (_) => _changeMethod(entry.key),
            )),
        ]);
      }),
      const SizedBox(height: 10),
      if (descriptions.containsKey(_method)) Text(descriptions[_method]!, style: const TextStyle(fontSize: 12, color: Color(0xFF60758A))),
      const SizedBox(height: 14),
      if (_method == 'dp' || _method == 'por') _amountField('Uang muka', _dp),
      if (_needsCod) _amountField(_method == 'dp' ? 'Sisa COD' : 'Nominal COD', _cod),
      if (_method == 'non-cod') _amountField('Nominal transfer', _nonCod),
      if (_method == 'por') _amountField('Sisa transfer POR', _por),
      const SizedBox(height: 2),
      Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: const Color(0xFFEAF2FA), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Total pesanan', style: TextStyle(fontSize: 12, color: AppTheme.navy)),
          const SizedBox(height: 4),
          Text(_displayTotal == null ? 'Belum tersedia' : _money(_displayTotal), style: const TextStyle(fontSize: 25, fontWeight: FontWeight.w800, color: AppTheme.navy)),
          const Divider(height: 20),
          _readonly('Total HPP', (o['totalHpp'] ?? o['total_hpp']) == null ? 'Belum tersedia' : _money(o['totalHpp'] ?? o['total_hpp'])),
          _readonly('Biaya admin', _displayAdmin == null ? 'Belum tersedia' : _money(_displayAdmin)),
          const Text('Ongkir tidak ditambahkan ke total pembayaran.', style: TextStyle(fontSize: 11, color: Color(0xFF60758A))),
        ])),
      if (_paymentChanged) ...[const SizedBox(height: 10), _notice('Harga satuan produk tidak berubah melalui edit pembayaran.')],
      const SizedBox(height: 18),
      const Divider(height: 1),
      const SizedBox(height: 14),
      Row(children: [const Icon(Icons.receipt_outlined, color: AppTheme.navy, size: 19), const SizedBox(width: 8),
        Expanded(child: Text(_method == 'por' ? 'Bukti pembayaran / pelunasan' : 'Bukti pembayaran', style: const TextStyle(fontWeight: FontWeight.w700, color: AppTheme.navy)))]),
      const SizedBox(height: 10),
      Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: const Color(0xFFF3F6FA), borderRadius: BorderRadius.circular(12)),
        child: Row(children: [Icon(_proof != null || _hasProof ? Icons.description_outlined : Icons.insert_drive_file_outlined, color: AppTheme.primary), const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_proof?.name ?? (_hasProof ? 'Bukti lama tersedia' : 'Belum ada bukti pembayaran'), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            Text(_proof != null ? 'File baru dipilih, belum disimpan' : 'JPG, JPEG, PNG, PDF • maks. 5 MB', style: const TextStyle(fontSize: 11, color: Color(0xFF60758A))),
          ])),
          if (_proof != null) IconButton(tooltip: 'Batalkan file baru', onPressed: _saving ? null : () => setState(() => _proof = null), icon: const Icon(Icons.close)),
        ])),
      const SizedBox(height: 8),
      OutlinedButton.icon(onPressed: _saving ? null : _pickProof, icon: const Icon(Icons.upload_file_outlined),
        label: Text(_proof != null || _hasProof ? 'Ganti bukti pembayaran' : 'Tambah bukti pembayaran'),
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46))),
      const SizedBox(height: 8),
      Text(_method == 'por' ? 'File baru mengganti bukti lama setelah disimpan/disetujui. Upload tidak otomatis menandai lunas.' : 'Jika tidak memilih file baru, bukti lama tetap dipertahankan.', style: const TextStyle(fontSize: 11, height: 1.4, color: Color(0xFF60758A))),
    ]);
  }

  Widget _orderHeader() => Container(
    margin: const EdgeInsets.only(bottom: 14), padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(color: AppTheme.navy, borderRadius: BorderRadius.circular(16)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Nomor pesanan', style: TextStyle(color: Color(0xFFD2E5F7), fontSize: 12)),
      const SizedBox(height: 4),
      SelectableText(widget.noPesanan, style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w700)),
      const SizedBox(height: 7),
      Text('Resi: ${_resi.isEmpty ? 'Belum tersedia' : _resi}', style: const TextStyle(color: Color(0xFFD2E5F7), fontSize: 12)),
      const SizedBox(height: 12),
      Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7), decoration: BoxDecoration(color: Colors.white.withAlpha(28), borderRadius: BorderRadius.circular(8)),
        child: Row(children: [Icon(_statusTidakSinkron || _approval ? Icons.info_outline : Icons.check_circle_outline, color: Colors.white, size: 17), const SizedBox(width: 7),
          Expanded(child: Text(_statusTidakSinkron ? 'Perlu pemeriksaan Admin Logistik' : _approval ? 'Perlu persetujuan Admin Logistik' : 'Dapat diedit langsung', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)))])),
      if (_statusTidakSinkron || _approval) ...[const SizedBox(height: 10), Text(_statusTidakSinkron ? _pesanStatusTidakSinkron : 'Perubahan tidak langsung mengubah pesanan asli.', style: const TextStyle(color: Color(0xFFD2E5F7), fontSize: 12, height: 1.4))],
    ]),
  );

  Widget _productsSection(List<Map> products) => Card(
    elevation: 0, color: Colors.white, margin: const EdgeInsets.only(bottom: 14),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(17), side: const BorderSide(color: Color(0xFFE3EBF3))),
    child: ExpansionTile(
      leading: const Icon(Icons.inventory_2_outlined, color: AppTheme.navy),
      title: Text('Produk pesanan (${products.length})', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppTheme.navy)),
      subtitle: const Text('Hanya dapat dilihat', style: TextStyle(fontSize: 12)),
      shape: const Border(), collapsedShape: const Border(),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (products.isEmpty) const Text('Data produk tidak tersedia.'),
        for (final item in products) ...[
          const Divider(),
          Text(_str(_map(item['produk'])['nama_produk']), style: const TextStyle(fontWeight: FontWeight.w700, color: AppTheme.navy)),
          const SizedBox(height: 10),
          _readonly('Variasi', _str(_map(item['produk'])['variasi'])),
          _readonly('SKU', _str(item['sku'])),
          _readonly('Jumlah', _str(item['jumlah'])),
          _readonly('Harga', item['harga'] == null ? 'Belum tersedia' : _money(item['harga'])),
          _readonly('HPP', item['hpp'] == null ? 'Belum tersedia' : _money(item['hpp'])),
          if (_str(item['catatan']).isNotEmpty) _ProductNoteView(note: _str(item['catatan'])),
        ],
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final o = _order;
    final products = (_raw?['informasiProduk'] is List)
        ? (_raw!['informasiProduk'] as List).whereType<Map>().toList()
        : <Map>[];
    return Scaffold(
      backgroundColor: const Color(0xFFF5F8FC),
      appBar: AppBar(backgroundColor: AppTheme.navy, foregroundColor: Colors.white,
        title: const Text('Edit / Hapus Pesanan')),
      body: _loading ? const Center(child: CircularProgressIndicator())
        : _error != null ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline, size: 45, color: Colors.red), const SizedBox(height: 12),
            Text(_error!, textAlign: TextAlign.center), TextButton.icon(onPressed: _load, icon: const Icon(Icons.refresh), label: const Text('Coba Lagi')),
          ])))
        : SafeArea(top: false, child: Form(key: _form, child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
          child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 600), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _orderHeader(),
            _section('Informasi Pembeli', Icons.person_outline, [
              _field('Nama Pembeli', _nama, icon: Icons.badge_outlined),
              _field('Nomor WhatsApp', _phone, icon: Icons.phone_outlined, keyboard: TextInputType.phone),
            ]),
            _section('Alamat Pengiriman', Icons.location_on_outlined, [
              _shippingFields(),
              _field('Alamat Lengkap', _alamat, lines: 3, icon: Icons.home_outlined),
            ]),
            _section('Pembayaran', Icons.payments_outlined, [_paymentFields(o)]),
            _section('Waktu & Catatan Pesanan', Icons.calendar_today_outlined, [
              _field('Tanggal Order', _tanggal, readOnly: true, onTap: _chooseDate, icon: Icons.calendar_today_outlined),
              if (_dateNotice != null) ...[_notice(_dateNotice!, warning: true), const SizedBox(height: 12)],
              _field('Tanggal Chat Masuk', _chatMasuk, required: false, readOnly: true, onTap: _chooseChatDate, icon: Icons.schedule_outlined),
              _field('Catatan Pesanan', _notes, required: false, lines: 3, icon: Icons.notes_outlined),
            ]),
            _productsSection(products),
            FilledButton.icon(onPressed: _saving || _statusTidakSinkron ? null : _save,
              icon: _saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.save_outlined),
              label: Text(_saving ? 'Memproses...' : (_approval ? 'Ajukan Edit' : 'Simpan Perubahan')),
              style: FilledButton.styleFrom(backgroundColor: AppTheme.navy, minimumSize: const Size.fromHeight(52))),
            const SizedBox(height: 10),
            OutlinedButton.icon(onPressed: _saving || _statusTidakSinkron || (!_deleteDirect && !_deleteRequest) ? null : _delete,
              icon: const Icon(Icons.delete_outline), label: Text(_deleteRequest ? 'Ajukan Hapus Pesanan' : 'Hapus Pesanan'),
              style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFB42318), minimumSize: const Size.fromHeight(48), side: const BorderSide(color: Color(0xFFE8B4AF)))),
            if (!_deleteDirect && !_deleteRequest) ...[const SizedBox(height: 10), _notice('Status pengiriman perlu diperiksa oleh Admin Logistik sebelum pesanan dapat dihapus.', warning: true)],
          ]))),
        ))),
    );
  }
}

/// Menampilkan subset HTML catatan Quill sebagai teks Flutter, bukan WebView.
/// Tag asing tidak dijalankan; tidak memuat gambar, link, atau script.
class _ProductNoteView extends StatelessWidget {
  const _ProductNoteView({required this.note});
  final String note;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Catatan', style: TextStyle(fontSize: 12, color: Colors.black54)),
        const SizedBox(height: 5),
        Text.rich(
          TextSpan(children: _noteSpans(note)),
          style: const TextStyle(fontSize: 12, height: 1.45),
        ),
      ],
    ),
  );
}

String _decodeNoteEntities(String value) {
  const names = <String, String>{
    'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'",
    'nbsp': '\u00a0', 'bull': '•', 'ndash': '–', 'mdash': '—',
  };
  return value.replaceAllMapped(
    RegExp(r'&(#x[0-9a-f]+|#[0-9]+|[a-z]+);', caseSensitive: false),
    (match) {
      final key = match[1]!;
      if (!key.startsWith('#')) return names[key.toLowerCase()] ?? match[0]!;
      final hex = key.toLowerCase().startsWith('#x');
      final code = int.tryParse(key.substring(hex ? 2 : 1), radix: hex ? 16 : 10);
      if (code == null || code <= 0 || code > 0x10ffff ||
          (code >= 0xd800 && code <= 0xdfff)) {
        return match[0]!;
      }
      return String.fromCharCode(code);
    },
  );
}

List<TextSpan> _noteSpans(String source) {
  if (!RegExp(r'</?(?:p|div|br|ul|ol|li|strong|b|em|i|u|s|span|mark|h[1-6])\b',
      caseSensitive: false).hasMatch(source)) {
    return [TextSpan(text: source)];
  }
  final safe = source.replaceAll(
    RegExp(r'<(script|style)\b[^>]*>[\s\S]*?</\1\s*>', caseSensitive: false), '',
  );
  final spans = <TextSpan>[];
  final tags = <String>[];
  final styles = <TextStyle>[const TextStyle()];
  final lists = <String>[];
  final counters = <int>[];
  var atLineStart = true;
  void emit(String text) {
    if (text.isEmpty) return;
    spans.add(TextSpan(text: text, style: styles.last));
    atLineStart = text.endsWith('\n');
  }
  void newline({bool force = false}) {
    if (force || (!atLineStart && spans.isNotEmpty)) emit('\n');
  }
  for (final token in RegExp(r'<!--[\s\S]*?-->|<[^>]*>|[^<]+|<').allMatches(safe)) {
    final value = token[0]!;
    if (!value.startsWith('<') || value == '<') {
      final text = _decodeNoteEntities(value);
      // Abaikan whitespace pemisah markup, pertahankan isi teks paragraf.
      if (text.trim().isEmpty && atLineStart && text.contains('\n')) continue;
      emit(text);
      continue;
    }
    final match = RegExp(r'^<\s*(/?)\s*([a-zA-Z0-9]+)').firstMatch(value);
    if (match == null) continue;
    final tag = match[2]!.toLowerCase();
    final closing = match[1] == '/';
    if (tag == 'br') { newline(force: true); continue; }
    if (tag == 'ul' || tag == 'ol') {
      newline();
      if (closing) {
        if (lists.isNotEmpty) { lists.removeLast(); counters.removeLast(); }
      } else {
        lists.add(tag); counters.add(0);
      }
      continue;
    }
    final block = tag == 'p' || tag == 'div' || tag == 'li' ||
        RegExp(r'^h[1-6]$').hasMatch(tag);
    if (block) newline();
    if (closing) {
      final index = tags.lastIndexOf(tag);
      if (index >= 0) {
        tags.removeRange(index, tags.length);
        styles.removeRange(index + 1, styles.length);
      }
      continue;
    }
    if (tag == 'li') {
      var prefix = '• ';
      if (lists.isNotEmpty && lists.last == 'ol') {
        counters[counters.length - 1]++;
        prefix = '${counters.last}. ';
      }
      final indent = lists.length > 1 ? List.filled(lists.length - 1, '  ').join() : '';
      emit('$indent$prefix');
    }
    if (!block && !const ['strong', 'b', 'em', 'i', 'u', 's', 'strike', 'span', 'mark'].contains(tag)) continue;
    var style = styles.last;
    final attrs = value.toLowerCase();
    if (tag == 'b' || tag == 'strong' || RegExp(r'^h[1-6]$').hasMatch(tag) ||
        RegExp(r'font-weight\s*:\s*(?:bold|[6-9]00)').hasMatch(attrs)) {
      style = style.copyWith(fontWeight: FontWeight.bold);
    }
    if (tag == 'i' || tag == 'em' || RegExp(r'font-style\s*:\s*italic').hasMatch(attrs)) {
      style = style.copyWith(fontStyle: FontStyle.italic);
    }
    final underline = tag == 'u' || RegExp(r'text-decoration[^;]*underline').hasMatch(attrs);
    final strike = tag == 's' || tag == 'strike' || RegExp(r'text-decoration[^;]*line-through').hasMatch(attrs);
    if (underline || strike) {
      style = style.copyWith(decoration: TextDecoration.combine([
        if (style.decoration != null) style.decoration!,
        if (underline) TextDecoration.underline,
        if (strike) TextDecoration.lineThrough,
      ]));
    }
    final bg = RegExp(r'background(?:-color)?\s*:\s*#([0-9a-f]{6}|[0-9a-f]{3})\b').firstMatch(attrs);
    if (bg != null) {
      var hex = bg[1]!;
      if (hex.length == 3) hex = hex.split('').map((c) => '$c$c').join();
      style = style.copyWith(backgroundColor: Color(0xff000000 | int.parse(hex, radix: 16)));
    } else if (tag == 'mark' || RegExp(r'background(?:-color)?\s*:\s*(?:yellow|rgb\(255,\s*245,\s*157\))').hasMatch(attrs)) {
      style = style.copyWith(backgroundColor: const Color(0xfffff59d));
    }
    if (!value.endsWith('/>')) { tags.add(tag); styles.add(style); }
  }
  // Buang newline penutup paragraf, bukan isi catatan.
  while (spans.isNotEmpty && spans.last.text == '\n') { spans.removeLast(); }
  return spans;
}