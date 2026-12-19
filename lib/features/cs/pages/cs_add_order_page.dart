import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:path_provider/path_provider.dart';

import '../../../app/app_theme.dart';
import '../../../core/network/api_client.dart';
import '../../orders/services/cs_order_updates.dart';
import '../widgets/cs_product_note_editor.dart';
import '../widgets/mengantar_address_picker.dart';
import '../models/mengantar_shipping.dart';
import '../services/mengantar_service.dart';

class CsAddOrderPage extends StatefulWidget {
  final VoidCallback onCancel;
  final bool isLeader;

  const CsAddOrderPage({
    super.key,
    required this.onCancel,
    this.isLeader = false,
  });

  @override
  State<CsAddOrderPage> createState() => _CsAddOrderPageState();
}

class _ProductInput {
  int? categoryId;
  String? product;
  String? sku;
  String? variant;
  num? hpp;
  bool loadingProducts = false;
  String? productsError;

  final qty = TextEditingController(text: '1');
  QuillController noteEditor;
  _ProductInput({QuillController? editor}) : noteEditor = editor ?? QuillController.basic();
  final List<XFile> photos = [];

  void dispose() {
    qty.dispose();
    noteEditor.dispose();
  }
}

class _CategoryOption {
  final int id;
  final String name;
  const _CategoryOption(this.id, this.name);
}

class _VariantOption {
  final String sku;
  final String name;
  final num hpp;
  const _VariantOption(this.sku, this.name, this.hpp);
}

class _ProductOption {
  final String name;
  final List<_VariantOption> variants;
  const _ProductOption(this.name, this.variants);
}

class _CsAddOrderPageState extends State<CsAddOrderPage> with WidgetsBindingObserver {
  static const _storage = FlutterSecureStorage();
  String? _orderNumber;
  String? _responsibleName;
  int? _responsibleUserId;
  bool _loadingIdentity = true;
  String? _identityError;

  String get responsibleName => _responsibleName ?? 'Belum dimuat';
  List<_CategoryOption> _categories = [];
  final Map<int, List<_ProductOption>> _productsByCategory = {};
  bool _loadingCategories = true;
  String? _categoriesError;

  Future<String> _bearerToken() async {
    final token = await _storage.read(key: 'auth_token');
    if (token == null || token.trim().isEmpty) {
      throw StateError('Token login tidak ditemukan. Silakan login ulang.');
    }
    return token;
  }

  String _apiError(Object error, String fallback) {
    if (error is DioException) {
      if (error.response?.statusCode == 401) return 'Sesi login sudah tidak valid.';
      if (error.response?.statusCode == 404) return 'Endpoint API tidak ditemukan.';
      return 'Tidak dapat mengambil data dari Laravel (${error.response?.statusCode ?? 'koneksi'}).';
    }
    if (error is FormatException || error is StateError) return error.toString();
    return fallback;
  }

  Future<void> _loadCategories() async {
    setState(() { _loadingCategories = true; _categoriesError = null; });
    try {
      final token = await _bearerToken();
      final response = await ApiClient.dio.get<dynamic>(
        '/kategoris',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final body = response.data;
      if (body is! Map || body['success'] != true || body['data'] is! List) {
        throw const FormatException('Format daftar kategori tidak sesuai API.');
      }
      final parsed = <_CategoryOption>[];
      for (final entry in body['data'] as List) {
        if (entry is! Map) continue;
        final id = int.tryParse(entry['id']?.toString() ?? '');
        final name = (entry['nama_kategori'] ?? entry['nama'] ?? '').toString().trim();
        if (id != null && name.isNotEmpty) parsed.add(_CategoryOption(id, name));
      }
      if (!mounted) return;
      setState(() { _categories = parsed; _loadingCategories = false; });
    } catch (error) {
      if (!mounted) return;
      setState(() { _categoriesError = _apiError(error, 'Gagal memuat kategori.'); _loadingCategories = false; });
    }
  }

  Future<void> _selectCategory(_ProductInput item, int? categoryId, {bool forceReload = false}) async {
    setState(() {
      item.categoryId = categoryId;
      item.product = null;
      item.sku = null;
      item.variant = null;
      item.hpp = null;
      item.productsError = null;
      item.loadingProducts = categoryId != null &&
          (forceReload || !_productsByCategory.containsKey(categoryId));
    });
    _scheduleDraft();
    if (categoryId == null ||
        (!forceReload && _productsByCategory.containsKey(categoryId))) {
      return;
    }
    try {
      final token = await _bearerToken();
      final response = await ApiClient.dio.get<dynamic>(
        '/produk/$categoryId',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final body = response.data;
      if (body is! Map || body['success'] != true || body['data'] is! List) {
        throw const FormatException('Format daftar produk tidak sesuai API.');
      }
      final parsed = <_ProductOption>[];
      for (final raw in body['data'] as List) {
        if (raw is! Map) continue;
        final name = raw['nama_produk']?.toString().trim() ?? '';
        final variants = <_VariantOption>[];
        final list = raw['variasi'];
        if (list is List) {
          for (final v in list) {
            if (v is! Map) continue;
            final sku = v['sku']?.toString().trim() ?? '';
            final variation = (v['variasi'] ?? v['nama'] ?? '').toString().trim();
            final value = v['hpp'];
            final hpp = value is num ? value : num.tryParse(value?.toString() ?? '') ?? 0;
            if (sku.isNotEmpty) variants.add(_VariantOption(sku, variation.isEmpty ? sku : variation, hpp));
          }
        }
        if (name.isNotEmpty) parsed.add(_ProductOption(name, variants));
      }
      if (!mounted) return;
      setState(() {
        _productsByCategory[categoryId] = parsed;
        if (products.contains(item) && item.categoryId == categoryId) {
          item.loadingProducts = false;
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        if (products.contains(item) && item.categoryId == categoryId) {
          item.loadingProducts = false;
          item.productsError = _apiError(error, 'Gagal memuat produk.');
        }
      });
    }
  }
  MengantarAddress? _destination;
  MengantarCourier? _courier;
  List<MengantarCourier> _rates = [];
  final _weight = TextEditingController(text: '1');
  CancelToken? _rateCancel;
  int _rateGeneration = 0;
  bool _loadingRates = false;
  bool _ratesChecked = false;
  String? _rateError;
  final Set<String> _collapsedSections = {};
  double? get _weightKg => double.tryParse(_weight.text.replaceAll(',', '.'));
  bool get _needsCod => payment == 'COD' || payment == 'DP';
  bool get _validCourier => _destination != null && _destination!.valid && _courier != null &&
      _courier!.supports(_destination!, cod: _needsCod);
  int get shipping => _validCourier ? _courier!.special! : 0;
  void _clearRates() {
    ++_rateGeneration;
    _rateCancel?.cancel();
    _rates = [];
    _courier = null;
    _loadingRates = false;
    _ratesChecked = false;
    _rateError = null;
  }
  Future<void> _pickDestination() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final selected = await showModalBottomSheet<MengantarAddress>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (_) => MengantarAddressPicker(token: _bearerToken));
    if (!mounted || selected == null) return;
    setState(() { _destination = selected; _clearRates(); });
    _scheduleDraft();
  }
  Future<void> _checkRates() async {
    final destination = _destination;
    final kg = _weightKg;
    if (destination == null || !destination.valid || kg == null || !kg.isFinite || kg < .01) {
      showMessage('Pilih wilayah dan isi berat minimal 0,01 kg.'); return;
    }
    setState(() { _clearRates(); _loadingRates = true; });
    final generation = _rateGeneration;
    final cancel = CancelToken();
    _rateCancel = cancel;
    try {
      final token = await _bearerToken();
      if (!mounted || generation != _rateGeneration) return;
      final rates = await const MengantarService().rates(destination.id, kg, token, cancel);
      if (!mounted || generation != _rateGeneration) return;
      setState(() { _rates = rates; _loadingRates = false; _ratesChecked = true; });
    } catch (e) {
      if (!mounted || generation != _rateGeneration || cancel.isCancelled) return;
      setState(() { _loadingRates = false; _rateError = _apiError(e, 'Gagal memeriksa ongkir.'); });
    }
  }
  Widget _addressFields() {
    final destination = _destination;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      OutlinedButton.icon(
        onPressed: _pickDestination,
        icon: const Icon(Icons.location_on_outlined),
        label: Text(destination == null ? 'Cari wilayah atau kode pos' : '${destination.label} • ${destination.zip}', textAlign: TextAlign.start),
      ),
      const SizedBox(height: 12),
      field('Alamat Lengkap', address, lines: 3),
    ]);
  }

  // Prioritas operasional; kode tetap mengikuti kontrak Store Pesanan.
  static const _preferredCouriers = ['spx', 'JT', 'JNE', 'pos'];

  Widget _courierTile(MengantarCourier rate, int cheapest) {
    final selected = _courier == rate;
    final normal = rate.normal!;
    final special = rate.special!;
    final isCheapest = special == cheapest;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: selected ? const Color(0xFFE8F1FA) : const Color(0xFFF7FAFE),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: selected ? AppTheme.navy : const Color(0xFFDCE7F3)),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() => _courier = rate);
            _scheduleDraft();
          },
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(selected ? Icons.check_circle : Icons.radio_button_unchecked, color: AppTheme.navy, size: 21),
              ),
              const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(rate.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(rate.eta, style: const TextStyle(fontSize: 12, color: Colors.black54)),
                if (isCheapest) const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text('Termurah', style: TextStyle(fontSize: 11, color: Color(0xFF177245), fontWeight: FontWeight.w600)),
                ),
              ])),
              const SizedBox(width: 8),
              Flexible(child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                if (normal != special) Text(
                  'Normal ${rupiah(normal)}', textAlign: TextAlign.end,
                  style: TextStyle(fontSize: 11, color: Colors.black54, decoration: normal > special ? TextDecoration.lineThrough : null),
                ),
                Text(rupiah(special), textAlign: TextAlign.end, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppTheme.navy)),
                if (normal > special) Text(
                  'Hemat ${rupiah(normal - special)}', textAlign: TextAlign.end,
                  style: const TextStyle(fontSize: 11, color: Color(0xFF177245)),
                ),
              ])),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _shippingFields() {
    final destination = _destination;
    final available = destination == null ? <MengantarCourier>[] : _rates.where((r) => r.supports(destination, cod: _needsCod)).toList();
    final preferred = available.where((r) => _preferredCouriers.contains(r.code)).toList()
      ..sort((a, b) => _preferredCouriers.indexOf(a.code).compareTo(_preferredCouriers.indexOf(b.code)));
    final others = available.where((r) => !_preferredCouriers.contains(r.code)).toList()
      ..sort((a, b) {
        final byPrice = a.special!.compareTo(b.special!);
        return byPrice != 0 ? byPrice : a.code.compareTo(b.code);
      });
    // Bandingkan hanya layanan yang lolos validasi wilayah dan metode pembayaran.
    final cheapest = available.isEmpty ? 0 : available.map((r) => r.special!).reduce((a, b) => a < b ? a : b);
    final nonCodAvailable = destination == null ? 0 : _rates.where((r) => r.supports(destination, cod: false)).length;
    final kg = _weightKg;
    final validWeight = kg != null && kg.isFinite && kg >= .01;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextFormField(
        controller: _weight,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: const InputDecoration(labelText: 'Berat paket (kg)', prefixIcon: Icon(Icons.monitor_weight_outlined)),
        onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
        onChanged: (_) => setState(_clearRates),
        validator: (_) {
          final value = _weightKg;
          return value == null || !value.isFinite || value < .01 ? 'Berat minimal 0,01 kg' : null;
        },
      ),
      const SizedBox(height: 10),
      FilledButton.icon(
        onPressed: destination == null || !destination.valid || !validWeight || _loadingRates ? null : () {
          FocusManager.instance.primaryFocus?.unfocus();
          _checkRates();
        },
        icon: const Icon(Icons.local_shipping_outlined),
        label: Text(_loadingRates ? 'Memeriksa ongkir...' : _ratesChecked ? 'Cek ulang ongkir' : 'Cek Ongkir'),
      ),
      if (_loadingRates) const Padding(padding: EdgeInsets.only(top: 10), child: LinearProgressIndicator()),
      const SizedBox(height: 14),
      Row(children: [
        const Expanded(child: Text('Pilih Ekspedisi', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppTheme.navy))),
        Text(payment, style: const TextStyle(fontSize: 12, color: Colors.black54)),
      ]),
      const SizedBox(height: 6),
      if (destination == null)
        const Text('Pilih wilayah pengiriman di bagian Alamat terlebih dahulu.', style: TextStyle(fontSize: 12, color: Colors.black54))
      else if (!validWeight)
        const Text('Isi berat paket yang valid untuk memeriksa ongkir.', style: TextStyle(fontSize: 12, color: Colors.black54))
      else if (_loadingRates)
        const Text('Mengambil daftar ekspedisi dari Mengantar...', style: TextStyle(fontSize: 12, color: Colors.black54))
      else if (_rateError != null) ...[
        Text(_rateError!, style: const TextStyle(fontSize: 12, color: Colors.red)),
        TextButton(onPressed: _checkRates, child: const Text('Coba lagi')),
      ] else if (!_ratesChecked)
        const Text('Tekan Cek Ongkir untuk menampilkan pilihan ekspedisi.', style: TextStyle(fontSize: 12, color: Colors.black54))
      else if (available.isEmpty)
        Text(_needsCod && nonCodAvailable > 0
          ? 'Ada $nonCodAvailable layanan untuk NON COD/POR, tetapi dukungan COD belum terkonfirmasi. Periksa metode pembayaran di bagian Pembayaran.'
          : 'Belum ada layanan dengan tarif dan dukungan yang terkonfirmasi untuk alamat serta metode pembayaran ini.', style: const TextStyle(fontSize: 12, color: Colors.black54))
      else
        Text('${available.length} ekspedisi tersedia • pilih salah satu', style: const TextStyle(fontSize: 12, color: Colors.black54)),
      if (preferred.isNotEmpty) ...[
        const Padding(
          padding: EdgeInsets.only(top: 12),
          child: Text('Ekspedisi Prioritas', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppTheme.navy)),
        ),
        for (final rate in preferred) _courierTile(rate, cheapest),
      ],
      if (others.isNotEmpty) ...[
        const Padding(
          padding: EdgeInsets.only(top: 14),
          child: Text('Ekspedisi Lainnya', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppTheme.navy)),
        ),
        for (final rate in others) _courierTile(rate, cheapest),
      ],
      if (_validCourier) Padding(padding: const EdgeInsets.only(top: 10), child: Text('Dipilih: ${_courier!.name} • ${rupiah(shipping)}', style: const TextStyle(color: AppTheme.navy, fontWeight: FontWeight.w600))),
      const SizedBox(height: 8),
      const Text('Tarif sesuai API Mengantar untuk wilayah dan berat yang dipilih. Tarif setelah diskon otomatis masuk ke total pesanan. Biaya COD Mengantar belum dihitung pada endpoint ini.', style: TextStyle(fontSize: 11, color: Colors.black54)),
    ]);
  }

  // Bottom sheet searchable; mencari dari data API yang sudah dimuat.
  Future<T?> _searchOption<T>({
    required String title,
    required List<T> options,
    required String Function(T) labelOf,
    String Function(T)? subtitleOf,
  }) async {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        String query = '';
        return StatefulBuilder(
          builder: (context, updateSheet) {
            final filtered = options.where((option) {
              final text = '${labelOf(option)} ${subtitleOf?.call(option) ?? ''}'.toLowerCase();
              return text.contains(query.toLowerCase().trim());
            }).toList();
            return SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  16, 8, 16, MediaQuery.viewInsetsOf(context).bottom + 12,
                ),
                child: SizedBox(
                  height: (MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom) * 0.65,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 12),
                      TextField(
                        autofocus: true,
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search),
                          hintText: 'Ketik untuk mencari...',
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (value) => updateSheet(() => query = value),
                      ),
                      const SizedBox(height: 8),
                      Expanded(
                        child: filtered.isEmpty
                            ? const Center(child: Text('Data tidak ditemukan'))
                            : ListView.builder(
                                itemCount: filtered.length,
                                itemBuilder: (context, index) {
                                  final option = filtered[index];
                                  final subtitle = subtitleOf?.call(option);
                                  return ListTile(
                                    title: Text(labelOf(option)),
                                    subtitle: subtitle == null || subtitle.isEmpty ? null : Text(subtitle),
                                    onTap: () => Navigator.pop(sheetContext, option),
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _searchSelector({
    required String label,
    required String? selectedLabel,
    required VoidCallback? onTap,
    String? error,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: Icon(onTap == null ? Icons.lock_outline : Icons.search),
          errorText: error,
        ),
        child: Text(
          selectedLabel?.isNotEmpty == true ? selectedLabel! : 'Pilih $label',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: onTap == null ? Colors.black45 : AppTheme.navy),
        ),
      ),
    );
  }

  GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final _picker = ImagePicker();

  final buyer = TextEditingController();
  final phone = TextEditingController(text: '62');
  final address = TextEditingController();

  final cod = TextEditingController(text: '0');
  final nonCod = TextEditingController(text: '0');
  final dp = TextEditingController(text: '0');
  final por = TextEditingController(text: '0');

  final List<_ProductInput> products = [_ProductInput()];

  bool _submitting = false;
  double? _uploadProgress;
  // Jika respons POST tidak diterima, jangan otomatis kirim ulang pesanan.
  bool _submissionUncertain = false;
  String? _uncertainOrderNumber;
  bool _checkingSubmission = false;
  String payment = 'COD';
  XFile? paymentProof;

  DateTime chatDate = DateTime.now();
  DateTime orderDate = DateTime.now();

  Timer? _draftTimer;
  Future<void> _draftQueue = Future<void>.value();
  Map<String, dynamic>? _pendingDraft;
  int? _draftUser;
  bool _draftBusy = true;
  bool _draftMuted = false;
  bool _draftDirty = false;
  bool _draftError = false;
  String? _lastDraftJson;
  List<TextEditingController> get _draftControllers => [buyer, phone, address, cod, nonCod, dp, por, _weight];

  Future<Directory> _draftDirectory(int user) async {
    final root = await getApplicationSupportDirectory();
    final environment = Uri.encodeComponent(ApiClient.dio.options.baseUrl);
    return Directory('${root.path}/ddk_order_drafts/$environment/$user');
  }
  void _listenProduct(_ProductInput item) {
    item.qty.addListener(_scheduleDraft);
    item.noteEditor.addListener(_scheduleDraft);
  }
  void _scheduleDraft() {
    if (_draftMuted || _draftBusy || _pendingDraft != null || _draftUser == null || _submitting) return;
    if (!_hasUnsavedChanges && _lastDraftJson == null) return;
    _draftDirty = true;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 900), () { unawaited(_flushDraft()); });
  }
  Map<String, dynamic> _draftSnapshot({bool sending = false}) => {
    'buyer': buyer.text, 'phone': phone.text, 'address': address.text,
    'destination': _destination?.data, 'weight': _weight.text,
    'payment': payment, 'cod': cod.text, 'nonCod': nonCod.text, 'dp': dp.text, 'por': por.text,
    'proof': paymentProof?.path, 'chat': chatDate.toIso8601String(), 'order': orderDate.toIso8601String(),
    'uncertain': sending || _submissionUncertain,
    'number': _uncertainOrderNumber ?? _orderNumber,
    'products': products.map((p) => {'category': p.categoryId, 'product': p.product, 'sku': p.sku, 'variant': p.variant, 'hpp': p.hpp,
      'qty': p.qty.text, 'note': p.noteEditor.document.toDelta().toJson(), 'photos': p.photos.map((f) => f.path).toList()}).toList(),
  };
  Future<void> _flushDraft({bool sending = false}) {
    _draftTimer?.cancel();
    final user = _draftUser;
    if (user == null || _draftMuted || _draftBusy || _pendingDraft != null || (!_draftDirty && !sending)) return _draftQueue;
    _draftDirty = false;
    final snapshot = jsonEncode(_draftSnapshot(sending: sending));
    _draftQueue = _draftQueue.then((_) async {
      try {
        if (_lastDraftJson == snapshot) return;
        final dir = await _draftDirectory(user);
        await dir.create(recursive: true);
        final temp = File('${dir.path}/draft.tmp');
        await temp.writeAsString(snapshot, flush: true);
        await temp.rename('${dir.path}/draft.json');
        _lastDraftJson = snapshot;
        if (mounted && _draftError) setState(() => _draftError = false);
      } catch (_) {
        _draftDirty = true;
        if (mounted && !_draftError) setState(() => _draftError = true);
      }
    });
    return _draftQueue;
  }
  Future<void> _loadDraft(int user) async {
    if (_draftUser == user) return;
    _draftUser = user;
    try {
      final dir = await _draftDirectory(user);
      final file = File('${dir.path}/draft.json');
      if (await file.exists()) {
        final raw = jsonDecode(await file.readAsString());
        if (raw is Map && mounted) setState(() => _pendingDraft = Map<String, dynamic>.from(raw));
      }
    } catch (_) { if (mounted) setState(() => _draftError = true); }
    finally { if (mounted) setState(() => _draftBusy = false); }
  }
  Future<XFile> _persistDraftPhoto(XFile file) async {
    final user = _draftUser;
    if (user == null) return file;
    final dir = await _draftDirectory(user);
    final media = Directory('${dir.path}/media');
    await media.create(recursive: true);
    // Batasi ruang draft agar file lama tidak memenuhi penyimpanan perangkat.
    var bytes = 0;
    await for (final entry in media.list()) { if (entry is File) bytes += await entry.length(); }
    if (bytes + await file.length() > 150 * 1024 * 1024) {
      throw StateError('Penyimpanan draft mencapai 150 MB. Simpan atau buang draft terlebih dahulu.');
    }
    final ext = file.name.split('.').last.toLowerCase();
    final target = '${media.path}/${DateTime.now().microsecondsSinceEpoch}.$ext';
    await File(file.path).copy(target);
    return XFile(target);
  }
  Future<void> _clearDraft() async {
    _draftTimer?.cancel(); _draftDirty = false;
    final user = _draftUser;
    await _draftQueue;
    _lastDraftJson = null;
    _draftDirty = false;
    if (user == null) return;
    try {
      final dir = await _draftDirectory(user);
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) { if (mounted) setState(() => _draftError = true); }
  }
  Future<void> _discardDraft() async {
    if (_pendingDraft?['uncertain'] == true) { showMessage('Lanjutkan draft untuk memeriksa status simpan dahulu.'); return; }
    setState(() => _draftBusy = true);
    await _clearDraft();
    if (mounted) setState(() { _pendingDraft = null; _draftBusy = false; });
  }
  Future<void> _restoreDraft() async {
    final draft = _pendingDraft;
    if (draft == null || _draftBusy) return;
    setState(() => _draftBusy = true);
    _draftMuted = true;
    final restored = <_ProductInput>[];
    try {
      final rawProducts = draft['products'];
      if (rawProducts is! List || rawProducts.isEmpty) throw const FormatException('Draft produk tidak valid.');
      for (final raw in rawProducts) {
        if (raw is! Map || raw['note'] is! List) throw const FormatException('Draft catatan tidak valid.');
        final controller = QuillController(document: Document.fromJson(raw['note'] as List), selection: const TextSelection.collapsed(offset: 0));
        final item = _ProductInput(editor: controller);
        item.categoryId = int.tryParse('${raw['category']}');
        item.product = raw['product']?.toString(); item.sku = raw['sku']?.toString(); item.variant = raw['variant']?.toString();
        item.hpp = num.tryParse('${raw['hpp']}'); item.qty.text = raw['qty']?.toString() ?? '1';
        if (raw['photos'] is List) {
          for (final path in raw['photos'] as List) {
            if (path is String && await File(path).exists()) item.photos.add(XFile(path));
          }
        }
        restored.add(item);
      }
      final proof = draft['proof'];
      final restoredProof = proof is String && await File(proof).exists() ? XFile(proof) : null;
      if (!mounted) { for (final p in restored) { p.dispose(); } return; }
      final dest = draft['destination'];
      setState(() {
        for (final p in products) { p.dispose(); }
        products..clear()..addAll(restored);
        for (final p in products) { _listenProduct(p); }
        buyer.text = draft['buyer']?.toString() ?? ''; phone.text = draft['phone']?.toString() ?? '62'; address.text = draft['address']?.toString() ?? '';
        _destination = dest is Map ? MengantarAddress(dest) : null; _clearRates(); _weight.text = draft['weight']?.toString() ?? '1';
        payment = ['COD','NON COD','DP','POR'].contains(draft['payment']) ? draft['payment'] as String : 'COD';
        cod.text = draft['cod']?.toString() ?? '0'; nonCod.text = draft['nonCod']?.toString() ?? '0'; dp.text = draft['dp']?.toString() ?? '0'; por.text = draft['por']?.toString() ?? '0';
        paymentProof = restoredProof; chatDate = DateTime.tryParse('${draft['chat']}') ?? DateTime.now(); orderDate = DateTime.tryParse('${draft['order']}') ?? DateTime.now();
        if (draft['uncertain'] == true && draft['number'] is String) { _submissionUncertain = true; _uncertainOrderNumber = draft['number'] as String; _orderNumber = _uncertainOrderNumber; }
        _pendingDraft = null;
      });
      if (!_submissionUncertain) {
        for (final item in restored) {
          final category = item.categoryId; final sku = item.sku; final product = item.product;
          if (category == null) continue;
          await _selectCategory(item, category);
          if (!mounted) return;
          final options = _productsByCategory[category] ?? [];
          for (final option in options) {
            if (option.name != product) continue;
            for (final variant in option.variants) {
              if (variant.sku == sku) { setState(() { item.product = option.name; item.sku = sku; item.variant = variant.name; item.hpp = variant.hpp; }); break; }
            }
          }
        }
        showMessage('Draft dipulihkan. Cek ulang ekspedisi, produk, dan foto sebelum menyimpan.');
      }
    } catch (_) {
      if (_pendingDraft != null) { for (final p in restored) { p.dispose(); } }
      if (mounted) showMessage('Draft tidak dapat dipulihkan sepenuhnya. Periksa isian.');
    } finally {
      _draftMuted = false;
      if (mounted) { setState(() => _draftBusy = false); _scheduleDraft(); }
    }
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) unawaited(_flushDraft());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    for (final c in _draftControllers) { c.addListener(_scheduleDraft); }
    _listenProduct(products.first);
    _loadOrderIdentity();
    _loadCategories();
  }

  Future<void> _loadOrderIdentity() async {
    if (mounted) {
      setState(() {
        _loadingIdentity = true;
        _identityError = null;
        _orderNumber = null;
        _responsibleName = null;
        _responsibleUserId = null;
      });
    }

    try {
      final token = await _storage.read(key: 'auth_token');
      if (token == null || token.trim().isEmpty) {
        throw StateError('Token login tidak ditemukan. Silakan login ulang.');
      }

      final response = await ApiClient.dio.get<dynamic>(
        '/pesanan/create',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final body = response.data;
      if (body is! Map || body['success'] != true || body['data'] is! Map) {
        throw const FormatException('Format respons API nomor pesanan tidak valid.');
      }
      final data = Map<String, dynamic>.from(body['data'] as Map);
      final user = data['user'];
      final number = data['no_pesanan']?.toString().trim() ?? '';
      if (number.isEmpty || user is! Map) {
        throw const FormatException('Nomor pesanan atau data pengguna tidak tersedia.');
      }
      final userData = Map<String, dynamic>.from(user);
      final id = int.tryParse(userData['id']?.toString() ?? '');
      final name = userData['name']?.toString().trim() ?? '';
      if (id == null || id < 1 || name.isEmpty) {
        throw const FormatException('Identitas pengguna pada respons API tidak valid.');
      }

      if (!mounted) return;
      setState(() {
        _orderNumber = number;
        _responsibleName = name;
        _responsibleUserId = id;
        _loadingIdentity = false;
      });
      await _loadDraft(id);
    } catch (error) {
      if (!mounted) return;
      String message = 'Gagal mengambil nomor pesanan dari Laravel.';
      if (error is DioException) {
        switch (error.response?.statusCode) {
          case 401:
            message = 'Sesi login tidak valid. Silakan login ulang.';
            break;
          case 404:
            message = 'Endpoint GET /api/pesanan/create tidak ditemukan.';
            break;
          default:
            message = 'Tidak dapat menghubungi API Laravel. Periksa koneksi.';
        }
      } else if (error is StateError || error is FormatException) {
        message = error.toString().replaceFirst(RegExp(r'^(Bad state|FormatException): '), '');
      }
      setState(() {
        _identityError = message;
        _loadingIdentity = false;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_flushDraft());
    _draftTimer?.cancel();
    _rateCancel?.cancel();
    for (final controller in [
      buyer,
      phone,
      address,
      cod,
      nonCod,
      dp,
      por,
      _weight,
    ]) {
      controller.dispose();
    }

    for (final product in products) {
      product.dispose();
    }

    super.dispose();
  }

  int amount(TextEditingController controller) {
    final value = int.tryParse(controller.text.trim()) ?? 0;
    return value < 0 ? 0 : value;
  }

  // Nominal pembayaran merupakan nilai akhir yang diinput CS.
  // Ongkir hanya informasi ekspedisi, tidak ditambahkan otomatis.
  int get nilaiCod => _needsCod ? amount(cod) : 0;
  int get nilaiNonCod => payment == 'NON COD' ? amount(nonCod) : 0;
  int get nilaiDp => payment == 'DP' || payment == 'POR' ? amount(dp) : 0;
  int get nilaiPor => payment == 'POR' ? amount(por) : 0;
  int get subtotalProduk => (_needsCod ? amount(cod) : 0) +
      (payment == 'NON COD' ? amount(nonCod) : 0) + nilaiDp +
      (payment == 'POR' ? amount(por) : 0);
  int get totalPrice => subtotalProduk;

  Future<void> _changePayment(String nextPayment) async {
    if (nextPayment == payment) return;
    if (subtotalProduk > 0 || paymentProof != null) {
      final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('Ubah metode pembayaran?'),
        content: const Text('Nominal pembayaran dan bukti transfer sebelumnya akan dikosongkan. Produk dan alamat tetap tersimpan.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Ubah'))],
      ));
      if (confirmed != true || !mounted) return;
    }
    setState(() {
      payment = nextPayment;
      cod.text = '0'; nonCod.text = '0'; dp.text = '0'; por.text = '0';
      paymentProof = null;
      if (!_validCourier) _courier = null;
    });
    _scheduleDraft();
  }

  // Perhitungan HPP dari master produk Laravel.
  int get totalHpp => products.fold<int>(
        0,
        (sum, item) => sum + ((item.hpp ?? 0) * amount(item.qty)).round(),
      );

  int get totalJumlahProduk => products.fold<int>(
        0, (sum, item) => sum + amount(item.qty),
      );

  // Harga jual satuan dihitung dari total transaksi / seluruh pcs.
  double get hargaJualOtomatis => totalJumlahProduk > 0
      ? subtotalProduk / totalJumlahProduk
      : 0;

  String hargaJualApi() => hargaJualOtomatis.toStringAsFixed(2);

  // Pembulatan ke rupiah terdekat (3,33% dari COD).
  int get totalAdmin => (nilaiCod * 0.0333).round();

  int get nilaiTransaksi => totalPrice;

  String rupiah(int value) {
    final formatted = value.toString().replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
      (match) => '${match[1]}.',
    );
    return 'Rp$formatted';
  }

  String dateLabel(DateTime value) {
    final day = value.day.toString().padLeft(2, '0');
    final month = value.month.toString().padLeft(2, '0');
    return '$day/$month/${value.year}';
  }

  Future<void> selectDate({required bool isChat}) async {
    final selected = await showDatePicker(
      context: context,
      initialDate: isChat ? chatDate : orderDate,
      firstDate: DateTime(2024),
      lastDate: DateTime.now(),
    );

    if (!mounted || selected == null) return;

    setState(() {
      if (isChat) {
        chatDate = DateTime(selected.year, selected.month, selected.day,
            chatDate.hour, chatDate.minute, chatDate.second);
      } else {
        orderDate = DateTime(selected.year, selected.month, selected.day,
            orderDate.hour, orderDate.minute, orderDate.second);
      }
    });
    _scheduleDraft();
  }

  Future<void> selectPaymentProof() async {
    try {
      final result = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['jpg', 'jpeg', 'png', 'pdf']);
      final path = result.isEmpty ? null : result.first.path;
      final file = path == null ? null : XFile(path);
      if (file != null && await file.length() > 5 * 1024 * 1024) { showMessage('Bukti bayar maksimal 5 MB.'); return; }

      if (!mounted || file == null) return;

      final persisted = await _persistDraftPhoto(file);
      if (!mounted) return;
      setState(() { paymentProof = persisted; });
      _scheduleDraft();
    } catch (error) {
      showMessage('Tidak dapat memilih bukti bayar: $error');
    }
  }

  Future<void> selectProductPhotos(_ProductInput item) async {
    try {
      final files = await _picker.pickMultiImage(imageQuality: 85);

      if (!mounted || files.isEmpty) return;

      if (item.photos.length + files.length > 5) {
        showMessage('Maksimal 5 foto untuk setiap produk.');
        return;
      }

      final valid = <XFile>[];
      for (final file in files) {
        final ext = file.name.split('.').last.toLowerCase();
        if (['jpg', 'jpeg', 'png'].contains(ext) && await file.length() <= 5 * 1024 * 1024) valid.add(await _persistDraftPhoto(file));
      }
      if (!mounted || !products.contains(item)) return;
      if (valid.length != files.length) showMessage('Foto harus JPG/PNG dan maksimal 5 MB per file.');
      setState(() { item.photos.addAll(valid); });
      _scheduleDraft();
    } catch (error) {
      showMessage('Tidak dapat memilih foto produk: $error');
    }
  }

  // Dialog dapat digulir sehingga rincian validasi Laravel tidak terpotong.
  Future<void> _showDetailedError(String title, String message) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: SelectableText(message),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Tutup'),
          ),
        ],
      ),
    );
  }

  String _submissionErrorDetail(DioException error) {
    final status = error.response?.statusCode;
    final body = error.response?.data;
    final lines = <String>[
      if (status != null) 'HTTP $status',
      if (error.requestOptions.path.isNotEmpty)
        'Endpoint: ${error.requestOptions.method} ${error.requestOptions.path}',
    ];
    if (body is Map) {
      final msg = body['message'] ?? body['error'];
      if (msg != null && msg.toString().trim().isNotEmpty) {
        lines.add('Pesan server: $msg');
      }
      final data = body['data'];
      if (data is Map && data['message'] != null) {
        lines.add('Detail server: ${data['message']}');
      }
      final errors = body['errors'] ?? (data is Map ? data['errors'] : null);
      if (errors is Map && errors.isNotEmpty) {
        lines.add('Kesalahan validasi:');
        for (final entry in errors.entries) {
          final value = entry.value;
          final detail = value is List ? value.join('; ') : value.toString();
          lines.add('• ${entry.key}: $detail');
        }
      }
    } else if (body is String && body.trim().isNotEmpty) {
      // Jangan menampilkan halaman HTML error (berpotensi mengandung data server).
      if (!body.trimLeft().startsWith('<')) {
        lines.add('Pesan server: $body');
      }
    }
    if (status == 401) lines.add('Sesi login tidak valid. Login ulang.');
    if (status == 403) lines.add('Akun tidak memiliki hak akses membuat pesanan.');
    if (status == 404) lines.add('Endpoint atau data pesanan tidak ditemukan.');
    if (status == 422) {
      lines.add('Periksa field yang disebut dalam validasi.');
      final errors = body is Map ? body['errors'] : null;
      if (errors is Map && errors.containsKey('tanggal')) {
        final request = error.requestOptions.data;
        if (request is FormData) {
          for (final field in request.fields) {
            if (field.key == 'tanggal') {
              lines.add('Waktu input dikirim: ${field.value}');
              break;
            }
          }
        }
        lines.add('Periksa kesesuaian jam HP dan waktu/timezone Laravel.');
      }
    }
    if (status == 409) lines.add('Nomor pesanan bentrok; muat ulang nomor pesanan.');
    if (status != null && status >= 500) {
      lines.add('Terjadi kesalahan server. Periksa log Laravel berdasarkan waktu dan nomor pesanan.');
    }
    if (status == null) {
      lines.add('Jenis kegagalan koneksi: ${error.type.name}');
      lines.add('Tidak ada jawaban HTTP; pesanan mungkin sudah tersimpan. Periksa dahulu sebelum mengirim ulang.');
    }
    if (lines.length <= 2) lines.add('Tidak ada rincian tambahan dari server.');
    return lines.join('\n');
  }

  void showMessage(String message) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 7),
      ),
    );
  }

  void addProduct() {
    setState(() {
      final item = _ProductInput();
      _listenProduct(item);
      products.add(item);
    });
    _scheduleDraft();
  }

  void removeProduct(_ProductInput item) {
    if (products.length == 1) {
      showMessage('Minimal harus ada satu produk.');
      return;
    }

    setState(() {
      products.remove(item);
    });

    item.dispose();
    _scheduleDraft();
  }

  bool get _hasUnsavedChanges {
    if (buyer.text.trim().isNotEmpty || phone.text.trim() != '62' ||
        address.text.trim().isNotEmpty || _destination != null || _weight.text != '1' ||
        payment != 'COD' || paymentProof != null ||
        nilaiCod != 0 || nilaiNonCod != 0 || nilaiDp != 0 || nilaiPor != 0 ||
        products.length > 1) {
      return true;
    }
    final today = DateTime.now();
    if (!DateUtils.isSameDay(chatDate, today) ||
        !DateUtils.isSameDay(orderDate, today)) {
      return true;
    }
    return products.any((p) => p.categoryId != null || p.product != null ||
        p.variant != null || p.qty.text.trim() != '1' ||
        p.noteEditor.document.toPlainText().trim().isNotEmpty || p.photos.isNotEmpty);
  }

  Future<void> _requestCancel() async {
    if (_submitting || _checkingSubmission) {
      showMessage('Pengiriman sedang berlangsung. Jangan keluar dari formulir.');
      return;
    }
    if (_submissionUncertain) {
      showMessage('Status simpan belum pasti. Periksa nomor pesanan sebelum keluar.');
      return;
    }
    if (!_hasUnsavedChanges) {
      widget.onCancel();
      return;
    }
    final discard = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Keluar dari Tambah Pesanan?'),
        content: const Text('Data dan foto yang belum disimpan akan hilang.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Lanjut Isi')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Buang Isian & Keluar')),
        ],
      ),
    );
    if (discard == true && mounted) {
      _draftMuted = true;
      await _clearDraft();
      if (!mounted) return;
      _resetFormAfterSuccess();
      _draftMuted = false;
      _loadOrderIdentity();
      widget.onCancel();
    }
  }

  // Saat POST timeout, cek berdasarkan nomor pesanan yang sama. Tidak
  // melakukan POST ulang sampai petugas memverifikasi statusnya.
  Future<void> _checkUncertainSubmission() async {
    final number = _uncertainOrderNumber;
    if (number == null || _checkingSubmission) return;
    setState(() => _checkingSubmission = true);
    try {
      final token = await _bearerToken();
      final response = await ApiClient.dio.get<dynamic>(
        '/pesanan/detail/${Uri.encodeComponent(number)}',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final data = response.data;
      if (response.statusCode == 200 && data is Map && data['success'] == true &&
          data['data'] is Map) {
        if (!mounted) return;
        final savedBuyer = buyer.text.trim();
        await _completeSuccessfulSave(number, savedBuyer);
      } else {
        showMessage('Belum dapat memastikan pesanan tersimpan. Cek Pesanan Saya sebelum mengirim ulang.');
      }
    } on DioException catch (e) {
      if (!mounted) return;
      showMessage(e.response?.statusCode == 404
          ? 'Pesanan belum ditemukan. Pastikan lewat Pesanan Saya sebelum mencoba ulang.'
          : 'Belum dapat memeriksa status pesanan. Periksa koneksi dan coba cek lagi.');
    } catch (_) {
      showMessage('Tidak dapat memeriksa pesanan. Coba lagi saat koneksi stabil.');
    } finally {
      if (mounted) setState(() => _checkingSubmission = false);
    }
  }

  Future<void> _allowManualRetry() async {
    final allow = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sudah memeriksa pesanan?'),
        content: Text('Pastikan pesanan $_uncertainOrderNumber tidak ada di Pesanan Saya atau database Laravel. '
            'Mengirim ulang tanpa memastikan dapat menimbulkan pesanan ganda.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Belum, Batal')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Sudah, Belum Tersimpan')),
        ],
      ),
    );
    if (allow == true && mounted) {
      setState(() {
        _submissionUncertain = false;
        _uncertainOrderNumber = null;
      });
      _scheduleDraft();
      showMessage('Isian tetap tersimpan. Periksa lagi sebelum menekan Simpan.');
    }
  }

  void previewOrder() {
    // Tutup keyboard sebelum validasi / membuka preview.
    FocusManager.instance.primaryFocus?.unfocus();
    if (_submitting || _checkingSubmission || _draftBusy || _pendingDraft != null) return;
    if (_submissionUncertain) {
      showMessage('Status pesanan sebelumnya belum pasti. Periksa dahulu sebelum mengirim ulang.');
      return;
    }
    if (_loadingIdentity || _orderNumber == null || _responsibleUserId == null) {
      showMessage('Nomor pesanan dan akun login belum siap. Muat ulang terlebih dahulu.');
      return;
    }
    if (!_formKey.currentState!.validate() || buyer.text.trim().isEmpty || address.text.trim().isEmpty || address.text.length > 1000) {
      setState(_collapsedSections.clear);
      showMessage('Lengkapi semua kolom yang wajib diisi.');
      return;
    }

    final chatDay = DateUtils.dateOnly(chatDate);
    final orderDay = DateUtils.dateOnly(orderDate);
    if (orderDay.isBefore(chatDay)) {
      showMessage('Tanggal order tidak boleh sebelum tanggal chat masuk.');
      return;
    }

    final kg = _weightKg;
    if (_destination == null || !_validCourier || kg == null || !kg.isFinite || kg < .01) {
      setState(() {
        _collapsedSections.remove('02 · Alamat Pengiriman');
        _collapsedSections.remove('03 · Ekspedisi & Ongkir');
      });
      showMessage('Pilih wilayah, cek ongkir, dan pilih ekspedisi yang mendukung pembayaran.');
      return;
    }

    if (subtotalProduk <= 0) {
      showMessage('Nominal ${payment == 'DP' ? 'DP dan sisa COD' : payment} harus lebih dari Rp0.');
      return;
    }
    if (payment == 'COD' && amount(cod) <= 0) {
      showMessage('Nominal COD harus lebih dari Rp0.');
      return;
    }
    if (payment == 'NON COD' && amount(nonCod) <= 0) {
      showMessage('Nominal NON COD harus lebih dari Rp0.');
      return;
    }

    if (payment == 'DP' && (amount(dp) <= 0 || amount(cod) <= 0)) {
      showMessage('Isi nominal DP dan sisa COD.');
      return;
    }


    if (payment == 'POR' && amount(por) <= 0) {
      showMessage('Isi sisa pelunasan transfer POR.'); return;
    }
    if ((payment == 'NON COD' || payment == 'DP' || (payment == 'POR' && nilaiDp > 0)) && paymentProof == null) {
      showMessage('Bukti transfer wajib dilampirkan untuk metode $payment.');
      return;
    }

    if (!RegExp(r'^628[0-9]{7,12}$').hasMatch(phone.text.trim())) {
      showMessage('Nomor HP harus diawali 628 dan berisi 10–15 digit.');
      return;
    }

    if (totalJumlahProduk <= 0) {
      showMessage('Jumlah seluruh produk harus lebih dari nol.');
      return;
    }

    for (final item in products) {
      if (item.categoryId == null || item.product == null || item.sku == null) {
        showMessage('Pilih kategori, produk, dan variasi untuk setiap produk.');
        return;
      }

      if (amount(item.qty) < 1) {
        showMessage('Jumlah produk minimal 1.');
        return;
      }
      if (item.noteEditor.document.toPlainText().trim().isEmpty) {
        showMessage('Catatan Produk wajib diisi untuk setiap produk.');
        return;
      }
      if (item.photos.isEmpty || item.photos.length > 5) {
        showMessage('Setiap produk wajib memiliki 1 sampai 5 foto.');
        return;
      }
    }

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            10,
            20,
            MediaQuery.viewInsetsOf(context).bottom + 20,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Preview Pesanan (Belum Disimpan)',
                  style: TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.bold,
                    color: AppTheme.navy,
                  ),
                ),
                const SizedBox(height: 16),
                _info('Penanggung Jawab', responsibleName),
                _info('Pembeli', buyer.text),
                _info('Telepon', phone.text),
                _info('Provinsi', _destination!.province),
                _info('Kabupaten/Kota', _destination!.city),
                _info('Kecamatan', _destination!.district),
                _info('Desa', _destination!.village),
                _info('Kode Pos', _destination!.zip),
                _info('Alamat', address.text),
                _info('Ekspedisi', '${_courier!.name} • ${_weight.text} kg'),
                _info('Subtotal Produk', rupiah(subtotalProduk)),
                _info('Ongkir normal', rupiah(_courier!.normal!)),
                _info('Ongkir setelah diskon (info)', rupiah(shipping)),
                _info('Pembayaran', payment),
                _info('Jumlah Produk', '${products.length} jenis'),
                _info('Total HPP', rupiah(totalHpp)),
                _info('Total Nilai Transaksi', rupiah(nilaiTransaksi)),
                _info('Biaya Admin 3,33% COD', rupiah(totalAdmin)),
                _info('COD', rupiah(nilaiCod)),
                _info('NON COD', rupiah(nilaiNonCod)),
                _info('DP', rupiah(nilaiDp)),
                if (payment == 'POR') _info('Pelunasan Transfer', rupiah(nilaiPor)),
                _info('Total Harga API', rupiah(totalPrice)),
                const Divider(height: 28),
                ...products.map(
                  (item) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      '${item.product} — ${item.variant ?? '-'} (${item.qty.text} pcs) '
                      '• SKU ${item.sku ?? '-'} • HPP ${rupiah((item.hpp ?? 0).round())} '
                      '• ${item.photos.length} foto\nCatatan: ${item.noteEditor.document.toPlainText().trim()}',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Periksa data sebelum menyimpan ke server.',
                  style: TextStyle(color: Colors.deepOrange, fontSize: 12),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      FilledButton.icon(
                        onPressed: _submitting ? null : () async {
                          FocusManager.instance.primaryFocus?.unfocus();
                          Navigator.pop(context);
                          await _submitOrder();
                        },
                        icon: const Icon(Icons.cloud_upload_outlined),
                        label: const Text('Konfirmasi & Simpan Pesanan'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Kembali ke Form'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _dateTimeApi(DateTime date) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)} '
        '${two(date.hour)}:${two(date.minute)}:${two(date.second)}';
  }

  // CS Shell memakai IndexedStack. Halaman ini tidak otomatis di-dispose
  // ketika pindah tab, sehingga semua input harus dibersihkan secara eksplisit
  // setelah server benar-benar mengembalikan HTTP 201.
  void _resetFormAfterSuccess() {
    _clearRates();
    for (final item in products) {
      item.dispose();
    }
    buyer.clear();
    phone.text = '62';
    address.clear();
    cod.text = '0';
    nonCod.text = '0';
    dp.text = '0';
    por.text = '0';
    _weight.text = '1';
    setState(() {
      _formKey = GlobalKey<FormState>();
      products
        ..clear()
        ..add(_ProductInput());
      _listenProduct(products.first);
      _destination = null;
      _collapsedSections.clear();
      payment = 'COD';
      paymentProof = null;
      chatDate = DateTime.now();
      orderDate = DateTime.now();
      _orderNumber = null;
      _submissionUncertain = false;
      _uncertainOrderNumber = null;
    });
  }

  Future<bool> _showSaveSuccess(String number, String buyerName) async {
    return await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.check_circle, color: Color(0xFF0B8B65)),
            SizedBox(width: 10),
            Expanded(child: Text('Pesanan Berhasil Disimpan')),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Pesanan $buyerName telah berhasil ditambahkan ke Laravel.'),
            const SizedBox(height: 8),
            Text('No. Pesanan: $number',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            const Text('Beranda dan Pesanan Saya sedang diperbarui otomatis.'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Buat Pesanan Lagi')),
          FilledButton.icon(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            icon: const Icon(Icons.receipt_long_outlined),
            label: const Text('Lihat Pesanan Saya'),
          ),
        ],
      ),
    ) ?? false;
  }

  Future<void> _completeSuccessfulSave(String number, String savedBuyer) async {
    if (!mounted) return;
    _draftMuted = true;
    await _clearDraft();
    if (!mounted) return;
    _resetFormAfterSuccess();
    _draftMuted = false;
    CsOrderUpdates.orderCreated();
    final addAnother = await _showSaveSuccess(number, savedBuyer);
    if (!mounted) return;
    _loadOrderIdentity();
    if (!addAnother) widget.onCancel();
  }

  Future<void> _submitOrder() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_submitting || _submissionUncertain || _orderNumber == null || _responsibleUserId == null) return;
    setState(() { _submitting = true; _uploadProgress = null; });
    var postStarted = false;
    try {
      final token = await _bearerToken();
      final values = <String, dynamic>{
        'no_pesanan': _orderNumber!,
        'platform': 'meta',
        'tanggal': _dateTimeApi(DateTime.now()),
        'tanggal_order': _dateTimeApi(orderDate),
        'chat_masuk_at': _dateTimeApi(chatDate),
        'user_id': _responsibleUserId!,
        'nama_pembeli': buyer.text.trim(),
        'total_hpp': totalHpp,
        'total_harga': totalPrice,
        'total_admin': totalAdmin,
        'kurir': _courier!.code,
        'id_alamat_mengantar': _destination!.id,
        'PROVINCE_NAME': _destination!.province,
        'CITY_NAME': _destination!.city,
        'DISTRICT_NAME': _destination!.district,
        'SUBDISTRICT_NAME': _destination!.village,
        'ZIP_CODE': _destination!.zip,
        'alamat_lengkap': address.text.trim(),
        'phone': phone.text.trim(),
        'jenis_transaksi': payment == 'NON COD' ? 'non-cod' : payment.toLowerCase(),
        // Nominal sesuai metode, tanpa penambahan ongkir otomatis.
        'cod': nilaiCod,
        'non_cod': nilaiNonCod,
        'dp': nilaiDp,
        'por': nilaiPor,
      };
      if (paymentProof != null) {
        final file = File(paymentProof!.path);
        if (await file.length() > 5 * 1024 * 1024) {
          throw const FormatException('Bukti pembayaran melebihi 5 MB.');
        }
        values['bukti_bayar'] = await MultipartFile.fromFile(
          paymentProof!.path, filename: paymentProof!.name,
        );
      }
      for (var i = 0; i < products.length; i++) {
        final item = products[i];
        final prefix = 'pesanan_perproduk[$i]';
        values['$prefix[nama_produk]'] = item.product!;
        values['$prefix[variasi]'] = item.variant!;
        values['$prefix[sku]'] = item.sku!;
        values['$prefix[jumlah]'] = amount(item.qty);
        values['$prefix[hpp]'] = item.hpp ?? 0;
        values['$prefix[harga]'] = hargaJualApi();
        values['$prefix[catatan]'] = csProductNoteForApi(item.noteEditor);
        values['$prefix[status_pesanan]'] = 0;
        for (var j = 0; j < item.photos.length; j++) {
          final photo = item.photos[j];
          final ext = photo.name.split('.').last.toLowerCase();
          if (!['jpg', 'jpeg', 'png'].contains(ext)) {
            throw FormatException('Foto produk ${i + 1} nomor ${j + 1} harus JPG atau PNG.');
          }
          if (await File(photo.path).length() > 5 * 1024 * 1024) {
            throw FormatException('Foto produk ${i + 1} nomor ${j + 1} melebihi 5 MB.');
          }
          values['$prefix[foto_produk][$j]'] = await MultipartFile.fromFile(
            photo.path, filename: photo.name,
          );
        }
      }
      await _flushDraft(sending: true);
      if (!mounted) return;
      postStarted = true;
      final result = await ApiClient.dio.post<dynamic>(
        '/pesanan/store',
        data: FormData.fromMap(values),
        onSendProgress: (sent, total) {
          if (!mounted || total <= 0) return;
          final value = (sent / total).clamp(0.0, 1.0).toDouble();
          if (_uploadProgress == null || value - _uploadProgress! >= .05 || value == 1) setState(() => _uploadProgress = value);
        },
        options: Options(
          headers: {'Authorization': 'Bearer $token', 'Accept': 'application/json'},
          contentType: 'multipart/form-data',
          receiveTimeout: const Duration(seconds: 90),
          sendTimeout: const Duration(seconds: 90),
        ),
      );
      final savedBody = result.data;
      final validStatus = result.statusCode == 201 || result.statusCode == 200;
      if (!validStatus || savedBody is! Map || savedBody['success'] != true) {
        throw FormatException('Respons simpan pesanan tidak sesuai. '
            'HTTP ${result.statusCode}; pesan: '
            '${savedBody is Map ? (savedBody['message'] ?? savedBody['error'] ?? savedBody['data']) : savedBody}');
      }
      if (!mounted) return;
      final savedData = savedBody['data'];
      final savedOrder = savedData is Map ? savedData['pesanan'] : null;
      final savedNumber = (savedOrder is Map ? savedOrder['no_pesanan']?.toString() : null) ?? _orderNumber!;
      final savedBuyer = buyer.text.trim();
      await _completeSuccessfulSave(savedNumber, savedBuyer);
    } on DioException catch (error) {
      if (!mounted) return;
      final status = error.response?.statusCode;
      final detail = _submissionErrorDetail(error);
      if (postStarted && status == 409) {
        // Form tidak dihapus, hanya minta nomor pesanan baru.
        _loadOrderIdentity();
      } else if (postStarted && (status == null || status >= 500)) {
        setState(() {
          _submissionUncertain = true;
          _uncertainOrderNumber = _orderNumber;
        });
      }
      await _showDetailedError('Gagal Menyimpan Pesanan', detail);
    } catch (error) {
      if (!mounted) return;
      if (postStarted) setState(() { _submissionUncertain = true; _uncertainOrderNumber = _orderNumber; });
      await _showDetailedError('Gagal Menyimpan Pesanan',
          'Gagal memproses permintaan: $error');
    } finally {
      if (mounted) {
        setState(() { _submitting = false; _uploadProgress = null; });
        if (_hasUnsavedChanges) { _draftDirty = true; unawaited(_flushDraft()); }
      }
    }
  }

  Widget _info(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(label, style: const TextStyle(color: Colors.black54)),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget section(String title, List<Widget> children) {
    return IgnorePointer(ignoring: _submissionUncertain && !title.startsWith('Status Pesanan'), child: Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE5EBF2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(onTap: () {
            FocusManager.instance.primaryFocus?.unfocus();
            setState(() { if (!_collapsedSections.remove(title)) _collapsedSections.add(title); });
          }, child: Row(children: [Expanded(child: Text(title, style: const TextStyle(color: AppTheme.navy, fontSize: 16, fontWeight: FontWeight.bold))),
            Icon(_collapsedSections.contains(title) ? Icons.expand_more : Icons.expand_less, color: AppTheme.navy),
          ])),
          Offstage(offstage: _collapsedSections.contains(title), child: ExcludeFocus(excluding: _collapsedSections.contains(title), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [const SizedBox(height: 16), ...children]))),
        ],
      ),
    ));
  }

  Widget field(
    String label,
    TextEditingController controller, {
    bool required = true,
    int lines = 1,
    TextInputType? keyboard,
    List<TextInputFormatter>? formatters,
    ValueChanged<String>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 13),
      child: TextFormField(
        controller: controller,
        onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
        maxLines: lines,
        maxLength: controller == address ? 1000 : null,
        keyboardType: keyboard,
        inputFormatters: formatters,
        onChanged: onChanged,
        decoration: InputDecoration(
          labelText: label,
          alignLabelWithHint: lines > 1,
        ),
        validator: (value) {
          final text = value?.trim() ?? '';

          if (required && text.isEmpty) {
            return '$label wajib diisi';
          }

          if (controller == phone &&
              !RegExp(r'^628[0-9]{7,12}$').hasMatch(text)) {
            return 'Nomor HP harus diawali 628';
          }

          return null;
        },
      ),
    );
  }

  Widget moneyField(String title, TextEditingController controller) {
    return field(
      title,
      controller,
      keyboard: TextInputType.number,
      formatters: [FilteringTextInputFormatter.digitsOnly],
      onChanged: (_) => setState(() {}),
    );
  }

  Widget dateField(String label, DateTime date, bool isChat) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 13),
      child: OutlinedButton.icon(
        onPressed: () => selectDate(isChat: isChat),
        icon: const Icon(Icons.calendar_today_outlined),
        label: Text('$label: ${dateLabel(date)}'),
        style: OutlinedButton.styleFrom(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.all(14),
        ),
      ),
    );
  }

  Future<void> _copyPreviousNote(_ProductInput item, int index) async {
    if (index <= 0 || !products.contains(item)) return;
    final source = products[index - 1].noteEditor.document;
    if (source.toPlainText().trim().isEmpty) { showMessage('Catatan produk sebelumnya masih kosong.'); return; }
    if (item.noteEditor.document.toPlainText().trim().isNotEmpty) {
      final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('Ganti catatan produk?'), content: const Text('Isi catatan saat ini akan diganti dengan catatan produk sebelumnya.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Salin'))],
      ));
      if (confirmed != true || !mounted || !products.contains(item)) return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final previous = item.noteEditor;
    final copied = Document.fromJson(jsonDecode(jsonEncode(source.toDelta().toJson())) as List);
    final replacement = QuillController(document: copied, selection: const TextSelection.collapsed(offset: 0));
    previous.removeListener(_scheduleDraft);
    replacement.addListener(_scheduleDraft);
    setState(() => item.noteEditor = replacement);
    WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
    _scheduleDraft();
  }

  Widget productCard(_ProductInput item, int index) {
    final names = item.categoryId == null
        ? <_ProductOption>[]
        : _productsByCategory[item.categoryId] ?? <_ProductOption>[];
    _ProductOption? chosen;
    for (final p in names) {
      if (p.name == item.product) { chosen = p; break; }
    }
    final variations = chosen?.variants ?? <_VariantOption>[];

    return Container(
      key: ObjectKey(item),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: const Color(0xFFF7FAFE),
        border: Border.all(color: const Color(0xFFDCE7F3)),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Produk ${index + 1}',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: AppTheme.navy,
                  ),
                ),
              ),
              if (products.length > 1)
                IconButton(
                  tooltip: 'Hapus produk',
                  onPressed: () => removeProduct(item),
                  icon: const Icon(Icons.delete_outline, color: Colors.red),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (_loadingCategories) const LinearProgressIndicator(),
          if (_categoriesError != null) ...[
            Text(_categoriesError!, style: const TextStyle(color: Colors.red)),
            TextButton(onPressed: _loadCategories, child: const Text('Ulangi Kategori')),
          ],
          _searchSelector(
            label: 'Kategori Produk',
            selectedLabel: item.categoryId == null ? null :
                _categories.where((c) => c.id == item.categoryId).map((c) => c.name).firstOrNull,
            onTap: _loadingCategories || _categories.isEmpty ? null : () async {
              final chosen = await _searchOption<_CategoryOption>(
                title: 'Cari Kategori Produk',
                options: _categories,
                labelOf: (c) => c.name,
              );
              if (chosen != null && mounted) _selectCategory(item, chosen.id);
            },
          ),
          const SizedBox(height: 13),
          if (item.loadingProducts) const LinearProgressIndicator(),
          if (item.productsError != null) ...[
            Text(item.productsError!, style: const TextStyle(color: Colors.red)),
            TextButton(onPressed: () {
              final id = item.categoryId;
              if (id != null) _selectCategory(item, id, forceReload: true);
            }, child: const Text('Ulangi Produk')),
          ],
          _searchSelector(
            label: 'Nama Produk',
            selectedLabel: item.product,
            onTap: item.loadingProducts || names.isEmpty ? null : () async {
              final chosen = await _searchOption<_ProductOption>(
                title: 'Cari Nama Produk',
                options: names,
                labelOf: (p) => p.name,
              );
              if (chosen != null && mounted) {
                setState(() {
                  item.product = chosen.name;
                  item.variant = null;
                  item.sku = null;
                  item.hpp = null;
                });
                _scheduleDraft();
              }
            },
          ),
          const SizedBox(height: 13),
          _searchSelector(
            label: 'Variasi Produk',
            selectedLabel: item.variant,
            onTap: variations.isEmpty ? null : () async {
              final chosen = await _searchOption<_VariantOption>(
                title: 'Cari Variasi Produk',
                options: variations,
                labelOf: (v) => v.name,
                subtitleOf: (v) => '${v.sku} • ${rupiah(v.hpp.round())}',
              );
              if (chosen != null && mounted) {
                setState(() {
                  item.sku = chosen.sku;
                  item.variant = chosen.name;
                  item.hpp = chosen.hpp;
                });
                _scheduleDraft();
              }
            },
          ),
          const SizedBox(height: 12),
          InputDecorator(
            decoration: const InputDecoration(labelText: 'SKU (otomatis)'),
            child: Text(item.sku ?? '-', style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 12),
          InputDecorator(
            decoration: const InputDecoration(labelText: 'HPP satuan (otomatis)'),
            child: Text(item.hpp == null ? '-' : rupiah(item.hpp!.round()), style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 13),
          Row(children: [
            IconButton(tooltip: 'Kurangi jumlah', onPressed: () { final n = amount(item.qty); if (n > 1) setState(() => item.qty.text = '${n - 1}'); }, icon: const Icon(Icons.remove_circle_outline)),
            Expanded(child: field('Jumlah', item.qty, keyboard: TextInputType.number, formatters: [FilteringTextInputFormatter.digitsOnly], onChanged: (_) => setState(() {}))),
            IconButton(tooltip: 'Tambah jumlah', onPressed: () => setState(() => item.qty.text = '${amount(item.qty) + 1}'), icon: const Icon(Icons.add_circle_outline)),
          ]),
          _info('Subtotal HPP', rupiah(((item.hpp ?? 0) * amount(item.qty)).round())),
          if (index > 0) Align(alignment: Alignment.centerRight, child: TextButton.icon(onPressed: () => _copyPreviousNote(item, index), icon: const Icon(Icons.content_copy, size: 16), label: const Text('Salin catatan produk sebelumnya'))),
          CsProductNoteEditor(key: ObjectKey(item.noteEditor), controller: item.noteEditor),
          OutlinedButton.icon(
            onPressed: () => selectProductPhotos(item),
            icon: const Icon(Icons.add_photo_alternate_outlined),
            label: Text('Pilih Foto Produk (${item.photos.length}/5)'),
          ),
          if (item.photos.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: item.photos.map((photo) {
                return Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(9),
                      child: Image.file(
                        File(photo.path),
                        width: 75,
                        height: 75,
                        fit: BoxFit.cover,
                        cacheWidth: 180,
                        cacheHeight: 180,
                      ),
                    ),
                    Positioned(
                      top: 0,
                      right: 0,
                      child: InkWell(
                        onTap: () {
                          setState(() {
                            item.photos.remove(photo);
                          });
                          _scheduleDraft();
                        },
                        child: const CircleAvatar(
                          radius: 11,
                          backgroundColor: Colors.red,
                          child: Icon(
                            Icons.close,
                            color: Colors.white,
                            size: 14,
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              }).toList(),
            ),
          ],
          const SizedBox(height: 8),
          const Text(
            'SKU dan HPP mengikuti variasi master produk Laravel.',
            style: TextStyle(fontSize: 11, color: Colors.black54),
          ),
        ],
      ),
    );
  }

  Widget _summaryPanel() {
    final canPreview = !_submitting && !_checkingSubmission && !_submissionUncertain && !_loadingIdentity && !_draftBusy && _pendingDraft == null && _orderNumber != null;
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE5EBF2)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Row(children: [
          Icon(Icons.receipt_long_outlined, color: AppTheme.navy),
          SizedBox(width: 8),
          Expanded(child: Text('06 · Ringkasan Transaksi', style: TextStyle(color: AppTheme.navy, fontSize: 16, fontWeight: FontWeight.bold))),
        ]),
        const SizedBox(height: 10),
        _info('Jumlah produk', '${products.length} jenis • $totalJumlahProduk pcs'),
        _info('Total HPP', rupiah(totalHpp)),
        _info('Subtotal barang', rupiah(subtotalProduk)),
        _info('Ekspedisi', _validCourier ? '${_courier!.name} • ${_weight.text} kg' : 'Belum dipilih'),
        _info('Ongkir normal', _validCourier ? rupiah(_courier!.normal!) : '-'),
        _info('Diskon ongkir', _validCourier ? rupiah(_courier!.normal! - shipping) : '-'),
        _info('Ongkir diskon (info)', _validCourier ? rupiah(shipping) : 'Belum dipilih'),
        _info('Admin COD', rupiah(totalAdmin)),
        const Divider(height: 20),
        _info('Pembayaran', payment),
        if (_needsCod) _info('COD', rupiah(nilaiCod)),
        if (payment == 'NON COD') _info('NON COD', rupiah(nilaiNonCod)),
        if (payment == 'DP' || payment == 'POR') _info('Uang muka', rupiah(nilaiDp)),
        if (payment == 'POR') _info('Sisa transfer', rupiah(nilaiPor)),
        const Divider(height: 20),
        Row(children: [
          const Expanded(child: Text('Total Pesanan', style: TextStyle(fontWeight: FontWeight.bold, color: AppTheme.navy))),
          Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight, child: Text(rupiah(totalPrice), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: AppTheme.navy)))),
        ]),
        const Padding(padding: EdgeInsets.only(top: 6), child: Text('Total mengikuti nominal pembayaran yang diinput. Ongkir tidak ditambahkan otomatis.', style: TextStyle(fontSize: 12, color: Colors.black54))),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: canPreview ? previewOrder : null,
          icon: const Icon(Icons.visibility_outlined, size: 18),
          label: Text(_submitting ? 'Menyimpan...' : 'Preview Pesanan'),
        ),
        if (_submitting) Padding(padding: const EdgeInsets.only(top: 10), child: LinearProgressIndicator(value: _uploadProgress == 1 ? null : _uploadProgress)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(18, 20, 18, 22),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [Color(0xFF103961), Color(0xFF145B91)],
              ),
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Tambah Pesanan',
                  style: TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 5),
                Text('${_orderNumber ?? "Memuat nomor"} • META', style: const TextStyle(color: Color(0xFFD2E5F7), fontSize: 12)),
                const SizedBox(height: 10),
                ValueListenableBuilder<TextEditingValue>(valueListenable: buyer, builder: (context, _, child) =>
                  ValueListenableBuilder<TextEditingValue>(valueListenable: phone, builder: (context, _, child) =>
                    ValueListenableBuilder<TextEditingValue>(valueListenable: address, builder: (context, _, child) {
                      final stages = [buyer.text.trim().isNotEmpty && RegExp(r'^628[0-9]{7,12}$').hasMatch(phone.text.trim()),
                        _destination != null && address.text.trim().isNotEmpty, _validCourier, subtotalProduk > 0,
                        products.every((p) => p.sku != null && amount(p.qty) > 0)];
                      final count = stages.where((v) => v).length;
                      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Data utama $count/5 • validasi lengkap saat preview', style: const TextStyle(color: Colors.white, fontSize: 11)),
                        const SizedBox(height: 5), LinearProgressIndicator(value: count / 5, backgroundColor: const Color(0xFF416589), color: const Color(0xFF61DBA8)),
                      ]);
                    }))),
              ],
            ),
          ),
          if (_draftBusy && _responsibleUserId != null) const LinearProgressIndicator(),
          if (_pendingDraft != null) Padding(padding: const EdgeInsets.all(10), child: Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Draft pesanan ditemukan', style: TextStyle(fontWeight: FontWeight.bold)),
            Text(_pendingDraft!['uncertain'] == true ? 'Status simpan perlu diperiksa.' : 'Lanjutkan isian sebelumnya atau mulai baru.'),
            Row(children: [Expanded(child: FilledButton(onPressed: _draftBusy ? null : _restoreDraft, child: const Text('Lanjutkan'))), const SizedBox(width: 8), Expanded(child: OutlinedButton(onPressed: _draftBusy || _pendingDraft!['uncertain'] == true ? null : _discardDraft, child: const Text('Buang draft')))]),
          ])))),
          if (_draftError) const Padding(padding: EdgeInsets.all(6), child: Text('Draft lokal tidak dapat disimpan/dibaca. Jangan tutup aplikasi sebelum menyimpan pesanan.', style: TextStyle(color: Colors.red, fontSize: 11))),
          Expanded(
            child: AbsorbPointer(
              absorbing: _submitting || _checkingSubmission || _loadingIdentity || (_draftBusy && _responsibleUserId != null) || _pendingDraft != null,
              child: Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsets.all(15),
                children: [
                  section('01 · Identitas Pesanan', [
                    InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'Penanggung Jawab Pesanan',
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                      child: Text(
                        _loadingIdentity
                            ? 'Memuat...'
                            : responsibleName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          color: AppTheme.navy,
                        ),
                      ),
                    ),
                    if (_identityError != null) ...[
                      const SizedBox(height: 10),
                      Text(_identityError!, style: const TextStyle(color: Colors.red)),
                      TextButton.icon(
                        onPressed: _loadOrderIdentity,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Coba Lagi'),
                      ),
                    ],
                    const SizedBox(height: 15),
                    dateField('Tanggal Chat Masuk', chatDate, true),
                    dateField('Tanggal Order', orderDate, false),
                    field('Nama Pembeli', buyer),
                    field(
                      'No. HP (awalan 628)',
                      phone,
                      keyboard: TextInputType.phone,
                      formatters: [FilteringTextInputFormatter.digitsOnly],
                      onChanged: (_) => setState(() {}),
                    ),
                    Align(alignment: Alignment.centerRight, child: TextButton.icon(onPressed: () async {
                      final clip = await Clipboard.getData('text/plain');
                      if (!mounted || clip?.text == null) return;
                      var number = clip!.text!.replaceAll(RegExp(r'[^0-9]'), '');
                      if (number.startsWith('0')) number = '62${number.substring(1)}';
                      if (number.startsWith('8')) number = '62$number';
                      if (!RegExp(r'^628[0-9]{7,12}$').hasMatch(number)) { showMessage('Nomor WhatsApp tidak valid.'); return; }
                      setState(() => phone.text = number);
                    }, icon: const Icon(Icons.content_paste, size: 16), label: const Text('Tempel nomor WhatsApp'))),
                  ]),

                  section('02 · Alamat Pengiriman', [_addressFields()]),

                  section('03 · Ekspedisi & Ongkir', [_shippingFields()]),

                  section('04 · Pembayaran', [
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final method in ['COD', 'NON COD', 'DP', 'POR'])
                        ChoiceChip(label: Text(method), selected: payment == method, onSelected: (_) => _changePayment(method)),
                    ]),
                    const SizedBox(height: 15),
                    if (payment == 'COD')
                      moneyField('Nominal COD (Rp)', cod),
                    if (payment == 'NON COD')
                      moneyField('Nominal NON COD (Rp)', nonCod),
                    if (payment == 'DP') ...[
                      moneyField('Nominal DP (Rp)', dp),
                      moneyField('Sisa COD (Rp)', cod),
                    ],
                    if (payment == 'POR') ...[
                      moneyField('Uang muka (Rp)', dp),
                      moneyField('Sisa transfer (Rp)', por),
                    ],
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text(
                        'Isi nominal akhir yang disepakati dengan pembeli. Ongkir hanya informasi dan tidak ditambahkan otomatis.',
                        style: TextStyle(fontSize: 12, color: Colors.black54),
                      ),
                    ),
                    if (payment != 'COD') ...[
                      OutlinedButton.icon(
                        onPressed: selectPaymentProof,
                        icon: const Icon(Icons.upload_file),
                        label: Text(
                          paymentProof == null
                              ? (payment == 'POR' && nilaiDp == 0 ? 'Bukti Transfer (Opsional)' : 'Pilih Bukti Transfer')
                              : 'Ganti Bukti Transfer',
                        ),
                      ),
                      if (paymentProof != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          paymentProof!.name,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                    ],
                  ]),

                  section('05 · Produk Pesanan', [
                    const Text(
                      'Kategori, produk, variasi, SKU, dan HPP diambil dari Laravel.',
                      style: TextStyle(fontSize: 12, color: Colors.black54),
                    ),
                    const SizedBox(height: 13),
                    for (int i = 0; i < products.length; i++)
                      productCard(products[i], i),
                    OutlinedButton.icon(
                      onPressed: addProduct,
                      icon: const Icon(Icons.add),
                      label: const Text('Tambah Produk Lagi'),
                    ),
                  ]),

                  if (_submissionUncertain) section('Status Pesanan Belum Pasti', [
                    Text('Nomor pesanan: ${_uncertainOrderNumber ?? '-'}'),
                    const SizedBox(height: 8),
                    const Text('Koneksi terputus saat simpan. Jangan kirim ulang sampai memastikan pesanan belum tersimpan.'),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: _checkingSubmission ? null : _checkUncertainSubmission,
                      icon: const Icon(Icons.fact_check_outlined),
                      label: Text(_checkingSubmission ? 'Memeriksa...' : 'Periksa Status di Laravel'),
                    ),
                    TextButton(
                      onPressed: _checkingSubmission ? null : _allowManualRetry,
                      child: const Text('Saya Sudah Memastikan Belum Tersimpan'),
                    ),
                  ]),
                  _summaryPanel(),
                  OutlinedButton(
                    onPressed: _submitting ? null : _requestCancel,
                    child: const Text('Kembali ke Pesanan'),
                  ),
                  const SizedBox(height: 20),
                ],
              ),
            ),
          ),
          ),
        ],
      ),
    );
  }
}