import 'dart:async';
import 'dart:math' as math;

import 'package:flax/services/audio_devices/audio_device.dart';
import 'package:flax/shared/audio/eq_filter.dart';

/// The playback trace's lines about where audio goes and the EQ on it. #226.

/// The platform reported [endpoint] as the output. The switch to its EQ comes
/// later, once the output has settled.
String describeOutputDetected(AudioEndpoint endpoint) =>
    'output detected: ${_deviceName(endpoint)} '
    '(${endpoint.type.stored}, ${endpoint.id.trim()})';

/// Flax now treats [endpoint] as the output, and is about to apply
/// [profileName]. Null when the EQ is left as it was.
String describeOutputSwitch(AudioEndpoint endpoint, String? profileName) =>
    'output is now ${_deviceName(endpoint)}, '
    '${profileName == null ? 'no EQ profile applied' : 'applying EQ profile "${profileName.trim()}"'}';

/// Some DACs pad their name with spaces.
String _deviceName(AudioEndpoint endpoint) {
  final name = endpoint.name.trim();
  return name.isEmpty ? 'unnamed device' : name;
}

/// The EQ as mpv was given it. [outputGainDb] is mpv's whole volume gain, so
/// it includes ReplayGain and any fade as well as the EQ's preamp and headroom.
String describeEqWrite({
  required EqEngine engine,
  required bool active,
  required List<double> gainsDb,
  required double outputGainDb,
  required bool playing,
}) {
  final cut = gainsDb.fold<double>(0, math.min);
  final boost = gainsDb.fold<double>(0, math.max);
  return [
    '${engine.name} ${active ? 'on' : 'off'}',
    if (active) 'cut ${_db(cut)}, boost ${_db(boost)}',
    'output gain ${_db(outputGainDb)}',
    playing ? 'while playing' : 'while paused',
  ].join(', ');
}

String _db(double value) {
  final fixed = value.toStringAsFixed(1);
  if (fixed == '0.0' || fixed == '-0.0') return '0 dB';
  return '${value > 0 ? '+' : ''}$fixed dB';
}

/// Records EQ writes without letting a slider drag flood the trace.
///
/// The first [linesPerBurst] writes are recorded as they happen: a change of
/// output can take several, and when each landed is what matters. Past that,
/// writes less than [quiet] apart are counted, and one line gives the last
/// once they stop.
class EqWriteTrace {
  EqWriteTrace(
    this._record, {
    this.quiet = const Duration(seconds: 1),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  static const linesPerBurst = 3;

  final void Function(String line) _record;
  final Duration quiet;
  final DateTime Function() _now;

  DateTime? _lastAt;
  int _writes = 0;
  String? _held;
  Timer? _timer;

  void written(String summary) {
    final now = _now();
    final lastAt = _lastAt;
    if (lastAt != null && now.difference(lastAt) >= quiet) flush();
    _lastAt = now;
    _writes++;
    if (_writes <= linesPerBurst) {
      _record('EQ written: $summary');
      return;
    }
    _held = summary;
    _timer?.cancel();
    _timer = Timer(quiet, flush);
  }

  /// Ends the burst, recording the last write if it was held back. The line
  /// carries that write's own time, since it is recorded later.
  void flush() {
    _timer?.cancel();
    _timer = null;
    final held = _held;
    if (held != null) {
      final time = _lastAt!.toIso8601String().split('T').last;
      _record(
        'EQ written ${_writes - linesPerBurst} more times, '
        'last at $time: $held',
      );
    }
    _held = null;
    _writes = 0;
  }
}
