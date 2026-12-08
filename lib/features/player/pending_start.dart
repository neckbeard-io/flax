/// Where the next file mpv opens should start, handed to mpv as it opens it.
///
/// A resume used to load the track paused and then seek, but a seek sent
/// while mpv is still opening the file is dropped. On a slow stream, such as
/// a phone on cellular in the car, the open outlasted the wait for it, the
/// seek was lost and the track started from the top. mpv's `on_load` hook
/// runs before the file is opened, and a `file-local-options/start` set there
/// opens it at that position, however long the open takes.
class PendingStart {
  String? _uri;
  Duration? _position;

  /// The next load of [uri] starts at [position]. Replaces any earlier one.
  void arm(String uri, Duration position) {
    _uri = uri;
    _position = position;
  }

  void clear() {
    _uri = null;
    _position = null;
  }

  bool get isArmed => _uri != null;

  /// The start for the file mpv is opening, [openFilename], if it is the one
  /// armed for. Taken once: the next load of it starts from the top.
  ///
  /// mpv_audio_kit hands a `file://` URI to mpv as a plain path, so either
  /// form names the armed file.
  Duration? take(String? openFilename) {
    final uri = _uri;
    if (uri == null || openFilename == null) return null;
    if (openFilename != uri && openFilename != _pathOf(uri)) return null;
    final position = _position;
    clear();
    return position;
  }

  static String? _pathOf(String uri) {
    final parsed = Uri.tryParse(uri);
    if (parsed == null || parsed.scheme != 'file') return null;
    try {
      return parsed.toFilePath();
    } catch (_) {
      return null;
    }
  }
}

/// [position] as mpv's `start` option takes it: seconds, to the millisecond.
String mpvStartOption(Duration position) =>
    (position.inMilliseconds / 1000).toStringAsFixed(3);
