import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import '../models/mengantar_shipping.dart';
import '../services/mengantar_service.dart';

class MengantarAddressPicker extends StatefulWidget {
  const MengantarAddressPicker({super.key, required this.token});
  final Future<String> Function() token;
  @override
  State<MengantarAddressPicker> createState() => _MengantarAddressPickerState();
}
class _MengantarAddressPickerState extends State<MengantarAddressPicker> {
  final _query = TextEditingController();
  Timer? _debounce;
  CancelToken? _cancel;
  int _generation = 0;
  bool _loading = false;
  String? _error;
  List<MengantarAddress> _results = [];
  void _changed(String value) {
    _debounce?.cancel();
    _cancel?.cancel();
    final generation = ++_generation;
    final keyword = value.trim();
    setState(() { _loading = keyword.length >= 3; _error = null; _results = []; });
    if (keyword.length < 3) return;
    _debounce = Timer(const Duration(milliseconds: 500), () => _search(keyword, generation));
  }
  Future<void> _search(String keyword, int generation) async {
    final cancel = CancelToken();
    _cancel = cancel;
    try {
      final token = await widget.token();
      if (!mounted || generation != _generation) return;
      final results = await const MengantarService().search(keyword, token, cancel);
      if (!mounted || generation != _generation) return;
      setState(() { _results = results; _loading = false; });
    } catch (e) {
      if (!mounted || generation != _generation || cancel.isCancelled) return;
      setState(() { _loading = false; _error = e is DioException && e.response?.statusCode == 401 ? 'Sesi berakhir. Login ulang.' : 'Gagal mencari wilayah. Coba lagi.'; });
    }
  }
  @override
  void dispose() { _debounce?.cancel(); _cancel?.cancel(); _query.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => SafeArea(child: Padding(
    padding: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.viewInsetsOf(context).bottom + 12),
    child: SizedBox(height: (MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom) * .68,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Cari wilayah pengiriman', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        TextField(controller: _query, autofocus: true, onChanged: _changed,
          decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: 'Kecamatan, desa, atau kode pos', suffixIcon: IconButton(icon: const Icon(Icons.clear), onPressed: () { _query.clear(); _changed(''); }))),
        if (_loading) const LinearProgressIndicator(),
        if (_error != null) TextButton(onPressed: () => _changed(_query.text), child: Text(_error!)),
        if (!_loading && _error == null && _results.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(_query.text.trim().length < 3 ? 'Ketik minimal 3 karakter.' : 'Wilayah tidak ditemukan. Coba kata kunci lain.')),
        Expanded(child: ListView.builder(itemCount: _results.length, itemBuilder: (context, i) {
          final a = _results[i];
          return ListTile(leading: const Icon(Icons.location_on_outlined), title: Text('${a.village}, ${a.district}'), subtitle: Text('${a.city}, ${a.province} • ${a.zip}'), trailing: const Icon(Icons.chevron_right), onTap: () => Navigator.pop(context, a));
        })),
      ]),
    ),
  ));
}
