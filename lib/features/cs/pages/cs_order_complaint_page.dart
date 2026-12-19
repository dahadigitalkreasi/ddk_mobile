import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_compress_next/video_compress_next.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:video_player/video_player.dart';

import '../../../app/app_theme.dart';
import '../../../core/network/api_client.dart';

class _ComplaintAttachment {
  final String name;
  final String path;
  final int size;

  const _ComplaintAttachment({
    required this.name,
    required this.path,
    required this.size,
  });
}

class CsOrderComplaintPage extends StatefulWidget {
  final String noPesanan;

  const CsOrderComplaintPage({super.key, required this.noPesanan});

  @override
  State<CsOrderComplaintPage> createState() => _CsOrderComplaintPageState();
}

class _CsOrderComplaintPageState extends State<CsOrderComplaintPage> {
  static const _storage = FlutterSecureStorage();
  static const _maxBytes = 5 * 1024 * 1024;
  static const _extensions = <String>[
    'jpg',
    'jpeg',
    'png',
    'webp',
    'mp4',
    'mov',
  ];

  final _keterangan = TextEditingController();
  final List<_ComplaintAttachment> _files = [];
  Map<String, dynamic>? _detail;
  bool _loading = true;
  bool _sending = false;
  double? _uploadProgress;
  bool _processingFiles = false;
  String? _processingLabel;
  String? _error;
  String? _statusInfo;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _keterangan.dispose();
    // Berkas sementara disimpan di cache perangkat dan dapat dibersihkan OS.
    super.dispose();
  }

  Map<String, dynamic> _asMap(dynamic value) =>
      value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

  Future<String> _token() async {
    final token = await _storage.read(key: 'auth_token');
    if (token == null || token.isEmpty) {
      throw StateError('Sesi login sudah berakhir. Silakan masuk kembali.');
    }
    return token;
  }

  String _friendlyError(Object error) {
    if (error is DioException) {
      final code = error.response?.statusCode;
      if (code == 401) {
        return 'Sesi login sudah berakhir. Silakan masuk kembali.';
      }
      if (code == 403) {
        return 'Akun ini tidak memiliki izin untuk mengajukan komplain.';
      }
      if (code == 404) {
        return 'Pesanan tidak ditemukan. Periksa kembali nomor pesanan.';
      }
      if (code == 405) {
        return 'Layanan pengajuan komplain belum tersedia. Hubungi admin.';
      }
      if (code == 408 || code == 429) {
        return 'Layanan sedang sibuk. Periksa riwayat komplain sebelum mencoba lagi.';
      }
      if (code == 413) {
        return 'Ukuran berkas terlalu besar. Pilih berkas yang lebih kecil.';
      }
      if (code == 422) {
        final body = _asMap(error.response?.data);
        final errors = _asMap(body['errors']);
        if (errors.containsKey('files') ||
            errors.keys.any((key) => key.toString().startsWith('files.'))) {
          return 'Bukti tidak sesuai. Gunakan foto atau video dengan ukuran maksimal 5 MB per file.';
        }
        return 'Data komplain belum sesuai. Periksa nomor pesanan dan bukti yang dipilih.';
      }
      if (code != null && code >= 500) {
        return 'Layanan sedang mengalami kendala. Coba lagi beberapa saat atau hubungi admin.';
      }
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.sendTimeout ||
          error.type == DioExceptionType.receiveTimeout) {
        return 'Waktu pengiriman habis. Periksa riwayat bukti sebelum mengirim ulang.';
      }
      if (error.type == DioExceptionType.connectionError) {
        return 'Koneksi ke layanan komplain terputus. Periksa internet atau hubungi admin.';
      }
      return 'Pengajuan belum dapat diselesaikan. Periksa riwayat komplain atau hubungi admin.';
    }
    if (error is StateError) {
      return error.message;
    }
    return 'Ada kendala saat memproses komplain. Silakan coba lagi.';
  }

  Future<void> _load() async {
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final token = await _token();
      final response = await ApiClient.dio.get<dynamic>(
        '/pesanan/komplain/${Uri.encodeComponent(widget.noPesanan)}',
        options: Options(
          headers: {
            'Authorization': 'Bearer $token',
            'Accept': 'application/json',
          },
        ),
      );
      final body = _asMap(response.data);
      if (body['success'] != true || body['data'] is! Map) {
        throw const FormatException('Respons detail komplain tidak sesuai.');
      }
      if (!mounted) {
        return;
      }
      // DIAGNOSTIK: periksa metadata bukti dari API tanpa mencetak token/URL.
      final detail = _asMap(body['data']);
      final rawEvidence = detail['bukti'];
      if (rawEvidence is List) {
        debugPrint('[BUKTI KOMPLAIN] jumlah=${rawEvidence.length}');
        for (var i = 0; i < rawEvidence.length; i++) {
          final item = _asMap(rawEvidence[i]);
          final rawPath = '${item['path'] ?? ''}';
          final uri = Uri.tryParse(rawPath);
          final path = uri?.queryParameters['path'] ?? uri?.path ?? rawPath;
          final extension = RegExp(r'\.([a-zA-Z0-9]+)$')
              .firstMatch(path)
              ?.group(1)
              ?.toLowerCase();
          debugPrint(
            '[BUKTI KOMPLAIN] index=$i '
            'fields=${item.keys.toList()} '
            'extension=${extension ?? '-'} '
            'tipe=${item['type'] ?? item['mime_type'] ?? '-'} '
            'punya_path=${rawPath.isNotEmpty} '
            'url_http=${uri?.scheme == 'https' || uri?.scheme == 'http'}',
          );
        }
      } else {
        debugPrint(
          '[BUKTI KOMPLAIN] bukti bukan List: ${rawEvidence.runtimeType}',
        );
      }
      setState(() => _detail = detail);
    } catch (error) {
      if (!mounted) {
        return;
      }
      // Dokumentasi API menyatakan 404 berarti pesanan tidak ditemukan,
      // bukan bukti bahwa pengajuan komplain belum ada.
      setState(() => _error = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  bool _isVideoFile(String name) =>
      RegExp(r'\.(mp4|mov)$', caseSensitive: false).hasMatch(name);

  Future<_ComplaintAttachment?> _prepareEvidence(PlatformFile original) async {
    final source = original.path;
    if (source == null || source.isEmpty) {
      throw StateError(
        'Berkas ${original.name} tidak dapat dibuka. Pilih ulang.',
      );
    }
    final originalFile = File(source);
    if (!await originalFile.exists()) {
      throw StateError(
        'Berkas ${original.name} sudah tidak tersedia. Pilih ulang.',
      );
    }
    final bytes = await originalFile.length();
    if (bytes == 0) {
      throw StateError('Berkas ${original.name} kosong. Pilih ulang.');
    }
    if (bytes <= _maxBytes) {
      if (_isVideoFile(original.name) &&
          await _validVideoDuration(source) == null) {
        throw StateError('Video tidak valid atau berdurasi 0 detik.');
      }
      return _ComplaintAttachment(
        name: original.name,
        size: bytes,
        path: source,
      );
    }

    if (_isVideoFile(original.name)) {
      return _compressVideo(original);
    }
    return _compressPhoto(original);
  }

  Future<_ComplaintAttachment?> _compressPhoto(PlatformFile original) async {
    final cache = await getTemporaryDirectory();
    // JPG lebih hemat ukuran untuk bukti foto. File asli tidak diubah.
    const attempts = <(int, int)>[
      (85, 1920),
      (75, 1600),
      (65, 1280),
      (50, 960),
      (35, 720),
    ];
    for (var i = 0; i < attempts.length; i++) {
      final (quality, dimension) = attempts[i];
      final output =
          '${cache.path}/komplain_${DateTime.now().microsecondsSinceEpoch}_$i.jpg';
      final result = await FlutterImageCompress.compressAndGetFile(
        original.path!,
        output,
        quality: quality,
        minWidth: dimension,
        minHeight: dimension,
        format: CompressFormat.jpeg,
        keepExif: false,
      );
      if (result == null) {
        continue;
      }
      final compressed = File(result.path);
      final length = await compressed.length();
      if (length > 0 && length <= _maxBytes) {
        return _ComplaintAttachment(
          name: '${_basename(original.name)}_compressed.jpg',
          size: length,
          path: compressed.path,
        );
      }
    }
    return null;
  }

  // Periksa video menggunakan decoder Android, bukan hanya metadata kompresor.
  // Video berdurasi 0 detik atau hanya berisi thumbnail tidak boleh di-upload.
  Future<Duration?> _validVideoDuration(String path) async {
    VideoPlayerController? controller;
    try {
      controller = VideoPlayerController.file(File(path));
      await controller.initialize();
      final value = controller.value;
      if (!value.isInitialized || value.hasError ||
          value.duration <= Duration.zero ||
          value.size.width <= 0 || value.size.height <= 0) {
        return null;
      }
      return value.duration;
    } catch (error) {
      debugPrint('[KOMPLAIN VALIDASI VIDEO] gagal: ${error.runtimeType}');
      return null;
    } finally {
      await controller?.dispose();
    }
  }

  Future<_ComplaintAttachment?> _compressVideo(PlatformFile original) async {
    final source = original.path!;
    final originalDuration = await _validVideoDuration(source);
    if (originalDuration == null) {
      throw StateError('Video asli tidak valid atau durasinya 0 detik.');
    }
    final seconds = originalDuration.inMilliseconds / 1000.0;
    // Sisakan ruang untuk audio AAC dan overhead MP4; bitrate bersifat target.
    // 4,4 MiB, bukan 5 MiB persis, agar tidak mudah melewati batas Laravel.
    const targetBytes = 4.4 * 1024 * 1024;
    const audioBudgetBps = 96000;
    final totalBudgetBps = (targetBytes * 8 / seconds).floor();
    final budgetVideoBps = (totalBudgetBps - audioBudgetBps).clamp(90000, 1600000);
    // Prioritaskan konfigurasi yang sudah terbukti berhasil pada perangkat uji:
    // video ~59,8 detik menghasilkan 4.835.687 byte dalam ~20 detik.
    // Bitrate adalah target; encoder perangkat dapat menaikkan nilai aktual.
    // Jika masih >5 MiB pada video lain, coba opsi lebih rendah.
    final attempts = <(int, int, double)>[
      (480, 270, 0.62),
      (480, 270, 0.48),
      (360, 202, 0.40),
    ];
    for (var i = 0; i < attempts.length; i++) {
      final (longSide, shortSide, factor) = attempts[i];
      final bitrate = (budgetVideoBps * factor).round();
      final cache = await getTemporaryDirectory();
      final outputPath = '${cache.path}/komplain_media3_'
          '${DateTime.now().microsecondsSinceEpoch}_$i.mp4';
      final stopwatch = Stopwatch()..start();
      try {
        debugPrint('[KOMPLAIN MEDIA3] percobaan=${i + 1} '
            'resolusi=${longSide}x$shortSide bitrate=$bitrate '
            'asli=${originalDuration.inMilliseconds}ms');
        final task = VideoCompressor.compress(
          source,
          options: CompressOptions(
            maxLongSide: longSide,
            maxShortSide: shortSide,
            videoBitrate: bitrate,
            maxFrameRate: 24,
            includeAudio: true,
            codec: VideoCodec.h264,
            outputPath: outputPath,
            deleteOrigin: false,
          ),
        );
        final result = await task.result;
        final produced = File(result.path);
        if (!await produced.exists()) {
          debugPrint('[KOMPLAIN MEDIA3] file hasil tidak ditemukan');
          continue;
        }
        final bytes = await produced.length();
        final duration = await _validVideoDuration(produced.path);
        final differentMs = duration == null
            ? -1
            : (originalDuration - duration).inMilliseconds.abs();
        debugPrint('[KOMPLAIN MEDIA3] ukuran=$bytes '
            'durasi=${duration?.inMilliseconds ?? 0}ms '
            'selisih=${differentMs}ms '
            'waktu=${stopwatch.elapsed.inSeconds}s');
        if (bytes <= 0 || bytes > _maxBytes ||
            duration == null || differentMs > 1000) {
          if (await produced.exists()) await produced.delete();
          continue;
        }
        // File output tetap berada di cache aplikasi hingga dikirim.
        return _ComplaintAttachment(
          name: '${_basename(original.name)}_compressed.mp4',
          size: bytes,
          path: produced.path,
        );
      } catch (error, stackTrace) {
        debugPrint('[KOMPLAIN MEDIA3] gagal pada ${stopwatch.elapsed.inSeconds}s: $error');
        debugPrintStack(stackTrace: stackTrace);
        final output = File(outputPath);
        if (await output.exists()) await output.delete();
      } finally {
        stopwatch.stop();
      }
    }
    debugPrint('[KOMPLAIN MEDIA3] tidak ada output valid <= 5 MB');
    return null;
  }

  String _basename(String name) => name
      .replaceFirst(RegExp(r'\.[^.]+$'), '')
      .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');

  Future<void> _pickFiles() async {
    if (_sending || _processingFiles) {
      return;
    }
    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: _extensions,
      );
      if (picked.isEmpty || !mounted) {
        return;
      }
      setState(() => _processingFiles = true);
      final additions = <_ComplaintAttachment>[];
      final failed = <String>[];
      for (var i = 0; i < picked.length; i++) {
        final original = picked[i];
        if (!mounted) {
          break;
        }
        setState(
          () => _processingLabel =
              'Menyiapkan bukti ${i + 1} dari ${picked.length}...',
        );
        try {
          final ext = (original.extension ?? original.name.split('.').last)
              .toLowerCase();
          if (!_extensions.contains(ext)) {
            failed.add(original.name);
            continue;
          }
          if (_files.any((f) => f.path == original.path) ||
              additions.any((f) => f.path == original.path)) {
            continue;
          }
          final prepared = await _prepareEvidence(original);
          if (prepared == null) {
            failed.add(original.name);
          } else {
            additions.add(prepared);
          }
        } catch (error, stackTrace) {
          debugPrint('[KOMPLAIN FILE] ${original.name}: $error');
          debugPrintStack(stackTrace: stackTrace);
          failed.add(original.name);
        }
      }
      if (!mounted) {
        return;
      }
      setState(() => _files.addAll(additions));
      if (failed.isNotEmpty) {
        _snack(
          '${failed.length} berkas tidak berhasil diperkecil ke 5 MB. '
          'Pilih foto/video yang lebih kecil atau coba rekam ulang.',
        );
      }
    } catch (error, stackTrace) {
      debugPrint('[KOMPLAIN PICKER] $error');
      debugPrintStack(stackTrace: stackTrace);
      _snack('Tidak bisa memilih atau memproses bukti. Silakan coba lagi.');
    } finally {
      if (mounted) {
        setState(() {
          _processingFiles = false;
          _processingLabel = null;
        });
      }
    }
  }

  Future<void> _submit() async {
    if (_sending || _processingFiles || _loading || _error != null) {
      return;
    }
    final order = _asMap(_detail?['pesanan']);
    final existing = _detail?['bukti'];
    if ('${order['pengajuanKomplain'] ?? ''}'.trim().isNotEmpty ||
        (existing is List && existing.isNotEmpty)) {
      _snack('Komplain sudah tercatat. Periksa status dan bukti yang tersedia.');
      return;
    }
    if (_files.isEmpty) {
      _snack('Tambahkan minimal satu foto atau video sebagai bukti komplain.');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Kirim komplain?'),
        content: Text(
          'Anda akan mengirim ${_files.length} bukti untuk pesanan ${widget.noPesanan}. Pastikan semuanya sudah benar.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Periksa Lagi'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Kirim Komplain'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _sending = true;
      _uploadProgress = null;
    });
    try {
      final token = await _token();
      final form = FormData();
      form.fields.add(MapEntry('no_pesanan', widget.noPesanan));
      final note = _keterangan.text.trim();
      if (note.isNotEmpty) form.fields.add(MapEntry('keterangan', note));
      for (final file in _files) {
        final localFile = File(file.path);
        if (!await localFile.exists()) {
          throw StateError('Berkas ${file.name} tidak ditemukan. Pilih ulang.');
        }
        final actualSize = await localFile.length();
        if (actualSize <= 0 || actualSize > _maxBytes) {
          throw StateError('Ukuran ${file.name} harus lebih dari 0 dan maksimal 5 MB.');
        }
        if (_isVideoFile(file.name)) {
          final duration = await _validVideoDuration(file.path);
          if (duration == null) {
            throw StateError('Video ${file.name} tidak valid atau durasinya 0 detik.');
          }
          debugPrint('[KOMPLAIN UPLOAD] video durasi=${duration.inMilliseconds}ms');
        }
        debugPrint('[KOMPLAIN UPLOAD] jenis=${_isVideoFile(file.name) ? 'video' : 'foto'} ukuran=$actualSize');
        final path = file.path;
        form.files.add(
          MapEntry(
            'files[]',
            await MultipartFile.fromFile(path, filename: file.name),
          ),
        );
      }
      final response = await ApiClient.dio.post<dynamic>(
        '/pesanan/komplain',
        data: form,
        onSendProgress: (sent, total) {
          if (!mounted || total <= 0) return;
          final progress = (sent / total).clamp(0.0, 1.0).toDouble();
          if (_uploadProgress == null ||
              progress == 1 || progress - _uploadProgress! >= 0.01) {
            setState(() => _uploadProgress = progress);
          }
        },
        options: Options(
          headers: {
            'Authorization': 'Bearer $token',
            'Accept': 'application/json',
          },
          contentType: 'multipart/form-data',
          // Upload foto/video bisa lebih lama daripada permintaan data biasa.
          sendTimeout: const Duration(minutes: 2),
          receiveTimeout: const Duration(minutes: 2),
        ),
      );
      final body = _asMap(response.data);
      if (body['success'] != true) {
        throw const FormatException(
          'Pengajuan komplain belum dapat dipastikan.',
        );
      }
      final saved = body['data'];
      if (saved is List && saved.length != _files.length) {
        debugPrint('[KOMPLAIN UPLOAD] jumlah_dikirim=${_files.length} jumlah_tercatat=${saved.length}');
        throw const FormatException('Jumlah bukti tersimpan tidak sesuai dengan jumlah yang dikirim.');
      }
      debugPrint('[KOMPLAIN UPLOAD] respons sukses, jumlah_tercatat=${saved is List ? saved.length : 'tidak tersedia'}');
      if (!mounted) {
        return;
      }
      setState(() {
        _files.clear();
        _keterangan.clear();
        _statusInfo =
            'Pengajuan komplain berhasil dikirim. Menunggu pemeriksaan admin.';
      });
      _snack('Komplain berhasil diajukan.');
      await _load();
    } catch (error) {
      // Diagnostic debug saja. Jangan cetak token maupun isi file.
      if (error is DioException) {
        final status = error.response?.statusCode;
        final serverBody = _asMap(error.response?.data);
        final serverMessage = serverBody['message'];
        final validationKeys = _asMap(serverBody['errors']).keys.join(', ');
        debugPrint(
          '[KOMPLAIN POST] status=${status ?? '-'} '
          'type=${error.type.name} '
          'path=${error.requestOptions.path} '
          'message=${serverMessage ?? '-'} '
          'fields=${validationKeys.isEmpty ? '-' : validationKeys}',
        );
      } else {
        debugPrint('[KOMPLAIN POST] ${error.runtimeType}: $error');
      }
      // Dokumen API menyatakan beberapa berkas mungkin tersimpan meskipun
      // upload berikutnya gagal, dan pengajuan ulang dapat menimpa berkas.
      // Karena itu, jangan retry otomatis ataupun menghapus pilihan pengguna.
      _snack(
        '${_friendlyError(error)} Jika proses sempat berjalan, periksa riwayat bukti sebelum mengirim ulang.',
      );
      await _load();
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
          _uploadProgress = null;
        });
      }
    }
  }

  String _statusText(String value) {
    switch (value.toLowerCase()) {
      case 'pending':
        return 'Menunggu Persetujuan';
      case 'approve':
        return 'Disetujui';
      case 'reject':
        return 'Ditolak';
      default:
        return value.isEmpty ? 'Belum Ada Pengajuan' : 'Sedang Diproses';
    }
  }

  Color _statusColor(String value) {
    switch (value.toLowerCase()) {
      case 'pending':
        return const Color(0xFFA65A04);
      case 'approve':
        return const Color(0xFF0B8B65);
      case 'reject':
        return const Color(0xFFB42332);
      default:
        return const Color(0xFF61758A);
    }
  }

  Widget _card({
    required String title,
    required IconData icon,
    required Widget child,
    String? subtitle,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFE5EBF2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: const Color(0xFFEAF3FA),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, color: AppTheme.primary, size: 20),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: AppTheme.navy,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          color: Color(0xFF718096),
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 102,
          child: Text(
            label,
            style: const TextStyle(color: Color(0xFF718096), fontSize: 12),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            value.isEmpty ? '-' : value,
            style: const TextStyle(
              fontSize: 12,
              color: AppTheme.navy,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );

  bool _isVideo(String url) {
    final parsed = Uri.tryParse(url);
    final path = parsed?.queryParameters['path'] ?? parsed?.path ?? url;
    return RegExp(r'\.(mp4|mov)$', caseSensitive: false).hasMatch(path);
  }

  bool _isVideoEvidence(Map<String, dynamic> item) {
    final type = '${item['mime_type'] ?? item['type'] ?? ''}'.toLowerCase();
    if (type == 'video' || type.startsWith('video/')) return true;
    if (type == 'image' || type.startsWith('image/')) return false;
    final extension = '${item['extension'] ?? ''}'.toLowerCase();
    if (extension == 'mp4' || extension == 'mov') return true;
    return _isVideo('${item['path'] ?? ''}');
  }

  Future<void> _openEvidence(String url, bool video, {bool local = false}) async {
    await showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        insetPadding: const EdgeInsets.all(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Bukti Komplain',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Flexible(
                child: video
                    ? _ComplaintVideo(url: url, local: local)
                    : InteractiveViewer(
                        child: local
                            ? Image.file(
                                File(url),
                                fit: BoxFit.contain,
                                errorBuilder: (context, error, stackTrace) =>
                                    const Padding(
                                      padding: EdgeInsets.all(25),
                                      child: Text('Foto tidak dapat dibuka.'),
                                    ),
                              )
                            : Image.network(
                          url,
                          fit: BoxFit.contain,
                          errorBuilder: (context, error, stackTrace) =>
                              const Padding(
                                padding: EdgeInsets.all(25),
                                child: Text(
                                  'Foto belum dapat dibuka. Silakan coba lagi.',
                                ),
                              ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final order = _asMap(_detail?['pesanan']);
    final evidence = (_detail?['bukti'] is List)
        ? (_detail!['bukti'] as List).whereType<Map>().map(_asMap).toList()
        : <Map<String, dynamic>>[];
    final complaintReason = '${order['komplain'] ?? ''}'.trim();
    final status = '${order['pengajuanKomplain'] ?? ''}';
    final statusColor = _statusColor(status);
    final busy = _sending || _processingFiles;
    final hasComplaint = status.isNotEmpty || evidence.isNotEmpty;
    final canSubmit = !hasComplaint && !_loading && _error == null;
    final photoCount = _files.where((f) => !_isVideoFile(f.name)).length;
    final videoCount = _files.length - photoCount;
    final totalMB = _files.fold<int>(0, (sum, file) => sum + file.size) /
        (1024 * 1024);

    return Scaffold(
      backgroundColor: const Color(0xFFF5F7FA),
      appBar: AppBar(
        backgroundColor: const Color(0xFF103961),
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text(
          'Komplain Pesanan',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            tooltip: 'Muat ulang',
            onPressed: busy ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
              decoration: const BoxDecoration(
                color: AppTheme.navy,
                borderRadius: BorderRadius.vertical(
                  bottom: Radius.circular(24),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'NOMOR PESANAN',
                    style: TextStyle(
                      fontSize: 11,
                      color: Color(0xFFD2E5F7),
                      letterSpacing: 1,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  SelectableText(
                    widget.noPesanan,
                    style: const TextStyle(
                      fontSize: 22,
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 15),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF27618F),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          status.isEmpty
                              ? Icons.assignment_outlined
                              : status == 'approve'
                              ? Icons.check_circle_outline
                              : status == 'reject'
                              ? Icons.cancel_outlined
                              : Icons.hourglass_top_rounded,
                          color: Colors.white,
                          size: 18,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            _loading
                                ? 'Memuat status...'
                                : _error != null
                                ? 'Status belum dapat diperiksa'
                                : status.isEmpty && evidence.isNotEmpty
                                ? 'Bukti tercatat • status belum tersedia'
                                : _statusText(status),
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(15, 18, 15, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _card(
                    title: 'Informasi Pesanan',
                    icon: Icons.receipt_long_outlined,
                    subtitle: 'Identitas pesanan yang akan diperiksa',
                    child: Column(
                      children: [
                        _infoRow('Pembeli', '${order['namaPembeli'] ?? '-'}'),
                        const Divider(height: 1, color: Color(0xFFEEF1F5)),
                        _infoRow(
                          'Nomor resi',
                          '${order['noResi'] ?? ''}'.trim().isEmpty
                              ? 'Belum ada resi'
                              : '${order['noResi']}',
                        ),
                        if (status.isNotEmpty) ...[
                          const Divider(height: 1, color: Color(0xFFEEF1F5)),
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Row(
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: statusColor,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Pengajuan: ${_statusText(status)}',
                                    style: TextStyle(
                                      color: statusColor,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (_loading) ...[
                          const SizedBox(height: 12),
                          const LinearProgressIndicator(minHeight: 3),
                        ],
                        if (_error != null) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFF3F2),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(
                                  Icons.info_outline,
                                  color: Color(0xFFB42332),
                                  size: 20,
                                ),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _error!,
                                        style: const TextStyle(
                                          color: Color(0xFF9D2834),
                                          fontSize: 12,
                                        ),
                                      ),
                                      TextButton.icon(
                                        onPressed: busy ? null : _load,
                                        icon: const Icon(
                                          Icons.refresh,
                                          size: 17,
                                        ),
                                        label: const Text('Coba lagi'),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (_statusInfo != null)
                    _card(
                      title: 'Informasi',
                      icon: Icons.check_circle_outline,
                      child: Text(
                        _statusInfo!,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  if (status.isNotEmpty || evidence.isNotEmpty)
                    _card(
                      title: 'Alasan Komplain',
                      icon: Icons.description_outlined,
                      subtitle: 'Keterangan yang disampaikan saat pengajuan',
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(13),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF6F8FB),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          complaintReason.isEmpty
                              ? 'Tidak ada keterangan tambahan.'
                              : complaintReason,
                          style: const TextStyle(
                            color: AppTheme.navy,
                            fontSize: 13,
                            height: 1.5,
                          ),
                        ),
                      ),
                    ),
                  if (hasComplaint)
                    _card(
                    title: 'Bukti Komplain',
                    icon: Icons.perm_media_outlined,
                    subtitle: '${evidence.length} bukti yang sudah tercatat',
                    child: evidence.isEmpty
                        ? Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 22,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF6F8FB),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Column(
                              children: [
                                Icon(
                                  Icons.collections_outlined,
                                  color: Color(0xFF9CA9B8),
                                  size: 28,
                                ),
                                SizedBox(height: 8),
                                Text(
                                  'Belum ada bukti komplain',
                                  style: TextStyle(
                                    color: Color(0xFF718096),
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          )
                        : LayoutBuilder(
                            builder: (context, constraints) {
                              final width = (constraints.maxWidth - 20) / 3;
                              return Wrap(
                                spacing: 10,
                                runSpacing: 10,
                                children: evidence.map((item) {
                                  final url = '${item['path'] ?? ''}';
                                  if (url.isEmpty) {
                                    return const SizedBox.shrink();
                                  }
                                  final isVideo = _isVideoEvidence(item);
                                  return InkWell(
                                    onTap: () => _openEvidence(url, isVideo),
                                    borderRadius: BorderRadius.circular(12),
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(12),
                                      child: SizedBox(
                                        width: width,
                                        height: width,
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: [
                                            if (!isVideo)
                                              Image.network(
                                                url,
                                                fit: BoxFit.cover,
                                                cacheWidth: 280,
                                                loadingBuilder:
                                                    (context, child, progress) {
                                                      if (progress == null) {
                                                        return child;
                                                      }
                                                      return const ColoredBox(
                                                        color: Color(
                                                          0xFFEAF3FA,
                                                        ),
                                                        child: Center(
                                                          child:
                                                              CircularProgressIndicator(
                                                                strokeWidth: 2,
                                                              ),
                                                        ),
                                                      );
                                                    },
                                                errorBuilder:
                                                    (
                                                      context,
                                                      error,
                                                      stackTrace,
                                                    ) => const ColoredBox(
                                                      color: Color(0xFFEAF3FA),
                                                      child: Center(
                                                        child: Icon(
                                                          Icons
                                                              .broken_image_outlined,
                                                          color:
                                                              AppTheme.primary,
                                                          size: 30,
                                                        ),
                                                      ),
                                                    ),
                                              )
                                            else
                                              const ColoredBox(
                                                color: Color(0xFFEAF3FA),
                                                child: Center(
                                                  child: Icon(
                                                    Icons
                                                        .play_circle_fill_outlined,
                                                    size: 38,
                                                    color: AppTheme.primary,
                                                  ),
                                                ),
                                              ),
                                            Positioned(
                                              bottom: 0,
                                              left: 0,
                                              right: 0,
                                              child: Container(
                                                color: const Color(0x990E3252),
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      vertical: 5,
                                                    ),
                                                child: Text(
                                                  isVideo
                                                      ? 'Putar video'
                                                      : 'Lihat foto',
                                                  textAlign: TextAlign.center,
                                                  style: const TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                }).toList(),
                              );
                            },
                          ),
                  ),
                  if (canSubmit)
                    _card(
                      title: 'Ajukan Komplain',
                      icon: Icons.edit_document,
                      subtitle: 'Jelaskan masalah dan tambahkan bukti',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextField(
                            controller: _keterangan,
                            enabled: !busy,
                            maxLines: 3,
                            maxLength: 1000,
                            decoration: InputDecoration(
                              labelText: 'Keterangan (opsional)',
                              hintText:
                                  'Contoh: Barang diterima dalam kondisi rusak',
                              hintStyle: const TextStyle(fontSize: 12),
                              alignLabelWithHint: true,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                          const SizedBox(height: 5),
                          if (_files.isEmpty)
                            InkWell(
                            onTap: busy ? null : _pickFiles,
                            borderRadius: BorderRadius.circular(14),
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 19,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF3F8FC),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: const Color(0xFFC9DCEB),
                                  width: 1.2,
                                ),
                              ),
                              child: Column(
                                children: [
                                  const Icon(
                                    Icons.add_photo_alternate_outlined,
                                    size: 32,
                                    color: AppTheme.primary,
                                  ),
                                  const SizedBox(height: 8),
                                  const Text(
                                    'Tambah Foto atau Video',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: AppTheme.navy,
                                      fontSize: 13,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  const Text(
                                    'Bisa memilih beberapa file sekaligus',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: Color(0xFF718096),
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          const Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.info_outline,
                                size: 16,
                                color: Color(0xFF718096),
                              ),
                              SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Maksimal 5 MB per file. Foto/video yang lebih besar akan dicoba dikompresi tanpa memotong durasi video.',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Color(0xFF718096),
                                    height: 1.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (_processingFiles) ...[
                            const SizedBox(height: 12),
                            const LinearProgressIndicator(minHeight: 3),
                            const SizedBox(height: 5),
                            Text(
                              _processingLabel ?? 'Menyiapkan berkas...',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ],
                          if (_files.isNotEmpty) ...[
                            const SizedBox(height: 17),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${_files.length} bukti dipilih',
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      color: AppTheme.navy,
                                    ),
                                  ),
                                ),
                                TextButton.icon(
                                  onPressed: busy ? null : _pickFiles,
                                  icon: const Icon(Icons.add, size: 17),
                                  label: const Text('Tambah lagi'),
                                ),
                              ],
                            ),
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Text(
                                '$photoCount foto • $videoCount video • '
                                '${totalMB.toStringAsFixed(2)} MB',
                                style: const TextStyle(
                                  fontSize: 12, color: Color(0xFF718096),
                                ),
                              ),
                            ),
                            ..._files.asMap().entries.map((entry) {
                              final file = entry.value;
                              final isVideo = _isVideoFile(file.name);
                              return Container(
                                margin: const EdgeInsets.only(bottom: 8),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF6F8FB),
                                  borderRadius: BorderRadius.circular(11),
                                ),
                                child: Row(
                                  children: [
                                    InkWell(
                                      onTap: busy ? null : () =>
                                          _openEvidence(file.path, isVideo, local: true),
                                      borderRadius: BorderRadius.circular(9),
                                      child: ClipRRect(
                                      borderRadius: BorderRadius.circular(9),
                                      child: SizedBox(
                                        width: 48,
                                        height: 48,
                                        child: isVideo
                                            ? const ColoredBox(
                                                color: Color(0xFFE6F0F8),
                                                child: Icon(
                                                  Icons.videocam_outlined,
                                                  color: AppTheme.primary,
                                                  size: 24,
                                                ),
                                              )
                                            : Image.file(
                                                File(file.path),
                                                fit: BoxFit.cover,
                                                cacheWidth: 144,
                                                errorBuilder:
                                                    (
                                                      context,
                                                      error,
                                                      stackTrace,
                                                    ) => const ColoredBox(
                                                      color: Color(0xFFE6F0F8),
                                                      child: Icon(
                                                        Icons
                                                            .broken_image_outlined,
                                                        color: AppTheme.primary,
                                                      ),
                                                    ),
                                              ),
                                      ),
                                    ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            file.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            '${(file.size / (1024 * 1024)).toStringAsFixed(2)} MB',
                                            style: const TextStyle(
                                              color: Color(0xFF718096),
                                              fontSize: 11,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'Hapus dari pilihan',
                                      onPressed: busy
                                          ? null
                                          : () {
                                              setState(
                                                () =>
                                                    _files.removeAt(entry.key),
                                              );
                                            },
                                      icon: const Icon(Icons.close, size: 19),
                                    ),
                                  ],
                                ),
                              );
                            }),
                          ],
                          if (_sending) ...[
                            const SizedBox(height: 12),
                            LinearProgressIndicator(value: _uploadProgress),
                            const SizedBox(height: 6),
                            Text(
                              _uploadProgress == null
                                  ? 'Menyiapkan pengiriman...'
                                  : _uploadProgress! >= 1
                                  ? 'Berkas terkirim, menunggu konfirmasi server...'
                                  : 'Mengirim bukti: ${(_uploadProgress! * 100).round()}%',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ],
                          const SizedBox(height: 18),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              onPressed: busy || _files.isEmpty ? null : _submit,
                              style: FilledButton.styleFrom(
                                backgroundColor: AppTheme.primary,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 15,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              icon: _sending
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.send_outlined),
                              label: Text(
                                _sending
                                    ? 'Mengirim komplain...'
                                    : 'Kirim Komplain (${_files.length})',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (hasComplaint)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEAF3FA),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.info_outline,
                            color: AppTheme.primary,
                            size: 19,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Komplain sudah tercatat. Lihat status dan bukti di atas.',
                              style: const TextStyle(
                                color: AppTheme.navy,
                                fontSize: 12,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ComplaintVideo extends StatefulWidget {
  final String url;
  final bool local;
  const _ComplaintVideo({required this.url, this.local = false});

  @override
  State<_ComplaintVideo> createState() => _ComplaintVideoState();
}

class _ComplaintVideoState extends State<_ComplaintVideo> {
  late final VideoPlayerController _controller;
  late final Future<void> _initialize;
  bool _seeking = false;
  double _seekSeconds = 0;
  double _speed = 1.0;

  @override
  void initState() {
    super.initState();
    _controller = widget.local
        ? VideoPlayerController.file(File(widget.url))
        : VideoPlayerController.networkUrl(Uri.parse(widget.url));
    _controller.addListener(_onVideoChanged);
    _initialize = _controller.initialize().then((_) {
      if (_controller.value.duration <= Duration.zero) {
        throw StateError('Durasi video 0 detik. File mungkin tidak valid.');
      }
    }).catchError((Object error, StackTrace stackTrace) {
      debugPrint('[KOMPLAIN VIDEO] gagal: ${error.runtimeType}');
      debugPrintStack(stackTrace: stackTrace);
      throw error;
    });
  }

  void _onVideoChanged() {
    if (mounted) setState(() {});
  }

  String _formatTime(Duration duration) {
    final seconds = duration.inSeconds < 0 ? 0 : duration.inSeconds;
    final minutes = (seconds ~/ 60).toString().padLeft(2, '0');
    final remaining = (seconds % 60).toString().padLeft(2, '0');
    if (seconds >= 3600) {
      final hours = (seconds ~/ 3600).toString().padLeft(2, '0');
      final mm = ((seconds % 3600) ~/ 60).toString().padLeft(2, '0');
      return '$hours:$mm:$remaining';
    }
    return '$minutes:$remaining';
  }

  Future<void> _skip(int seconds) async {
    final duration = _controller.value.duration;
    final next = _controller.value.position + Duration(seconds: seconds);
    final target = next < Duration.zero
        ? Duration.zero
        : (next > duration ? duration : next);
    await _controller.seekTo(target);
  }

  Future<void> _togglePlayback() async {
    if (_controller.value.isPlaying) {
      await _controller.pause();
    } else {
      if (_controller.value.position >= _controller.value.duration) {
        await _controller.seekTo(Duration.zero);
      }
      await _controller.play();
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onVideoChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _initialize,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return const Padding(
          padding: EdgeInsets.all(20),
          child: Text('Video tidak dapat diputar atau berdurasi 0 detik.'),
        );
      }
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      final value = _controller.value;
      final duration = value.duration;
      final maxSeconds = duration.inMilliseconds / 1000.0;
      final currentSeconds = value.position.inMilliseconds / 1000.0;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AspectRatio(
            aspectRatio: value.aspectRatio > 0 ? value.aspectRatio : 16 / 9,
            child: VideoPlayer(_controller),
          ),
          const SizedBox(height: 8),
          Slider(
            min: 0,
            max: maxSeconds > 0 ? maxSeconds : 1,
            value: (_seeking ? _seekSeconds : currentSeconds)
                .clamp(0.0, maxSeconds > 0 ? maxSeconds : 1).toDouble(),
            onChangeStart: (v) => setState(() {
              _seeking = true;
              _seekSeconds = v;
            }),
            onChanged: (v) => setState(() => _seekSeconds = v),
            onChangeEnd: (v) async {
              await _controller.seekTo(Duration(milliseconds: (v * 1000).round()));
              if (mounted) setState(() => _seeking = false);
            },
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(_formatTime(_seeking
                    ? Duration(milliseconds: (_seekSeconds * 1000).round())
                    : value.position)),
                Text(_formatTime(duration)),
              ],
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: 'Mundur 10 detik',
                onPressed: () => _skip(-10),
                icon: const Icon(Icons.replay_10),
              ),
              IconButton(
                tooltip: value.isPlaying ? 'Jeda' : 'Putar',
                onPressed: _togglePlayback,
                icon: Icon(value.isPlaying
                    ? Icons.pause_circle_filled
                    : Icons.play_circle_fill),
                iconSize: 44,
              ),
              IconButton(
                tooltip: 'Maju 10 detik',
                onPressed: () => _skip(10),
                icon: const Icon(Icons.forward_10),
              ),
              TextButton(
                onPressed: () async {
                  final next = _speed == 1.0 ? 1.5 : _speed == 1.5 ? 2.0 : 1.0;
                  await _controller.setPlaybackSpeed(next);
                  if (mounted) setState(() => _speed = next);
                },
                child: Text('${_speed}x'),
              ),
            ],
          ),
        ],
      );
    },
  );
}
