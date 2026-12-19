import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:vsc_quill_delta_to_html/vsc_quill_delta_to_html.dart';

/// Menggunakan field API `pesanan_perproduk[index][catatan]` yang sudah ada.
/// Teks polos tetap dikirim sebagai teks. Bila diformat, dikirim HTML ringkas.
/// Backend Laravel wajib memvalidasi dan merender HTML dengan sanitasi.
String csProductNoteForApi(QuillController controller) {
  final plain = controller.document.toPlainText().trim();
  if (plain.isEmpty) return '';
  final ops = controller.document.toDelta().toJson()
      .map((op) => Map<String, dynamic>.from(op)).toList();
  final hasFormatting = ops.any((op) {
    final attrs = op['attributes'];
    return attrs is Map && attrs.isNotEmpty;
  });
  if (!hasFormatting) return plain;
  return QuillDeltaToHtmlConverter(
    ops,
    ConverterOptions.forEmail(),
  ).convert().trim();
}

class CsProductNoteEditor extends StatefulWidget {
  const CsProductNoteEditor({super.key, required this.controller});
  final QuillController controller;

  @override
  State<CsProductNoteEditor> createState() => _CsProductNoteEditorState();
}

class _CsProductNoteEditorState extends State<CsProductNoteEditor> {
  static const _navy = Color(0xFF103961);
  static const _highlight = BackgroundAttribute('#fff59d');
  final _focusNode = FocusNode();
  final _scrollController = ScrollController();
  bool _expanded = false;

  @override
  void dispose() {
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  // Gunakan selection style aktual; tombol yang aktif dapat dimatikan kembali.
  bool _isActive(Attribute attribute) {
    final current = widget.controller.getSelectionStyle().attributes[attribute.key];
    return current != null && current.value == attribute.value;
  }

  void _toggle(Attribute attribute) {
    widget.controller.formatSelection(
      _isActive(attribute) ? Attribute.clone(attribute, null) : attribute,
    );
    _focusNode.requestFocus();
  }

  Widget _formatButton(IconData icon, String tooltip, Attribute attribute) {
    final active = _isActive(attribute);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: IconButton(
        tooltip: tooltip,
        isSelected: active,
        style: IconButton.styleFrom(
          minimumSize: const Size(44, 44),
          backgroundColor: active ? const Color(0xFFE4EDF8) : Colors.transparent,
          foregroundColor: active ? _navy : Colors.black87,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        onPressed: () => _toggle(attribute),
        icon: Icon(icon, size: 20),
      ),
    );
  }

  Widget _historyButton(IconData icon, String tooltip, VoidCallback action) {
    return IconButton(
      tooltip: tooltip,
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      onPressed: () {
        action();
        _focusNode.requestFocus();
      },
      icon: Icon(icon, size: 20),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Editor tetap terpasang ketika ukuran berubah. Controller dimiliki produk,
    // sehingga catatan tidak berpindah ke produk lain atau hilang saat rebuild.
    return Padding(
      padding: const EdgeInsets.only(bottom: 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(child: Text('Catatan Produk *',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
              AnimatedBuilder(
                animation: widget.controller,
                builder: (context, child) {
                  final filled = widget.controller.document.toPlainText().trim().isNotEmpty;
                  return Text(
                    filled ? 'Terisi' : 'Wajib diisi',
                    style: TextStyle(fontSize: 11,
                        color: filled ? const Color(0xFF0B8B65) : Colors.black54),
                  );
                },
              ),
              IconButton(
                tooltip: _expanded ? 'Perkecil editor' : 'Perbesar editor',
                onPressed: () => setState(() => _expanded = !_expanded),
                icon: Icon(_expanded ? Icons.fullscreen_exit : Icons.fullscreen, size: 22),
              ),
            ],
          ),
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border.all(color: const Color(0xFFCED8E4)),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  decoration: const BoxDecoration(
                    color: Color(0xFFF3F6FA),
                    borderRadius: BorderRadius.vertical(top: Radius.circular(9)),
                  ),
                  child: AnimatedBuilder(
                    animation: widget.controller,
                    builder: (context, child) => Wrap(
                      spacing: 0,
                      runSpacing: 0,
                      children: [
                        _formatButton(Icons.format_bold, 'Tebal', Attribute.bold),
                        _formatButton(Icons.format_italic, 'Miring', Attribute.italic),
                        _formatButton(Icons.format_list_bulleted, 'Daftar poin', Attribute.ul),
                        _formatButton(Icons.format_list_numbered, 'Daftar angka', Attribute.ol),
                        _formatButton(Icons.highlight, 'Sorot kuning', _highlight),
                        _historyButton(Icons.undo, 'Urungkan', widget.controller.undo),
                        _historyButton(Icons.redo, 'Ulangi', widget.controller.redo),
                      ],
                    ),
                  ),
                ),
                const Divider(height: 1),
                AnimatedSize(
                  duration: const Duration(milliseconds: 160),
                  alignment: Alignment.topCenter,
                  curve: Curves.easeOut,
                  child: SizedBox(
                    height: _expanded ? 280 : 150,
                    child: Localizations.override(
                      context: context,
                      delegates: const [FlutterQuillLocalizations.delegate],
                      child: QuillEditor(
                        controller: widget.controller,
                        focusNode: _focusNode,
                        scrollController: _scrollController,
                        config: const QuillEditorConfig(
                          padding: EdgeInsets.all(12),
                          placeholder: 'Contoh: nama, warna, ukuran, dan instruksi desain...',
                        ),
                      ),
                    ),
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(
                    children: [
                      const Expanded(child: Text('Khusus produk ini',
                          style: TextStyle(fontSize: 11, color: Colors.black54))),
                      AnimatedBuilder(
                        animation: widget.controller,
                        builder: (context, child) {
                          final count = widget.controller.document.toPlainText().trim().runes.length;
                          return Text('$count karakter',
                              style: const TextStyle(fontSize: 11, color: Colors.black54));
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 5),
            child: Text('Pilih teks atau aktifkan format sebelum mengetik. Ketuk lagi untuk menonaktifkan.',
                style: TextStyle(fontSize: 11, color: Colors.black54)),
          ),
        ],
      ),
    );
  }
}
