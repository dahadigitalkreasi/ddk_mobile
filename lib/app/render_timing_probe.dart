import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

// Diagnostik sementara untuk mode Profile. Tidak mencatat token/data pengguna.
class RenderTimingProbe {
  RenderTimingProbe() {
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  static const Duration _sampleDuration = Duration(seconds: 5);
  Timer? _timer;
  Timer? _firstFrameWatchdog;
  Stopwatch? _firstFrameClock;
  bool _firstFrameRecorded = false;
  String? _phase;
  final List<int> _buildUs = [];
  final List<int> _rasterUs = [];
  final List<int> _totalUs = [];
  int _over16 = 0;
  int _over32 = 0;
  int _startUs = 0;
  bool _disposed = false;

  void start(String phase) {
    if (_disposed) return;
    stop();
    _phase = phase;
    _firstFrameRecorded = false;
    _firstFrameClock = Stopwatch()..start();
    _firstFrameWatchdog = Timer(const Duration(seconds: 2), () {
      if (_phase == phase && !_firstFrameRecorded) {
        debugPrint('[RenderCheck] $phase: belum ada timing frame setelah 2 detik');
      }
    });
    _startUs = DateTime.now().microsecondsSinceEpoch;
    _buildUs.clear();
    _rasterUs.clear();
    _totalUs.clear();
    _over16 = 0;
    _over32 = 0;
    debugPrint('[RenderCheck] $phase: mulai (${_sampleDuration.inSeconds} detik)');
    _timer = Timer(_sampleDuration, () => stop());
  }

  void _onTimings(List<FrameTiming> timings) {
    if (_phase == null || _disposed) return;
    if (timings.isNotEmpty && !_firstFrameRecorded) {
      _firstFrameRecorded = true;
      _firstFrameWatchdog?.cancel();
      _firstFrameWatchdog = null;
      debugPrint('[RenderCheck] $_phase: timing frame pertama teramati setelah '
          '${_firstFrameClock?.elapsedMilliseconds ?? 0} ms');
    }
    for (final frame in timings) {
      final build = frame.buildDuration.inMicroseconds;
      final raster = frame.rasterDuration.inMicroseconds;
      final total = frame.totalSpan.inMicroseconds;
      _buildUs.add(build);
      _rasterUs.add(raster);
      _totalUs.add(total);
      if (total > 16000) _over16++;
      if (total > 32000) _over32++;
    }
  }

  String _maxMs(List<int> samples) {
    if (samples.isEmpty) return '-';
    final max = samples.reduce((a, b) => a > b ? a : b);
    return (max / 1000).toStringAsFixed(1);
  }

  void stop({String reason = 'selesai'}) {
    _firstFrameWatchdog?.cancel();
    _firstFrameWatchdog = null;
    _firstFrameClock?.stop();
    _firstFrameClock = null;
    _timer?.cancel();
    _timer = null;
    final phase = _phase;
    if (phase == null) return;
    _phase = null;
    final elapsedMs = (DateTime.now().microsecondsSinceEpoch - _startUs) ~/ 1000;
    debugPrint('[RenderCheck] $phase: $reason; durasi=${elapsedMs}ms; '
        'frame=${_totalUs.length}; >16ms=$_over16; >32ms=$_over32; '
        'maxBuild=${_maxMs(_buildUs)}ms; '
        'maxRaster=${_maxMs(_rasterUs)}ms; '
        'maxTotal=${_maxMs(_totalUs)}ms');
  }

  void dispose() {
    stop();
    _disposed = true;
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
  }
}
