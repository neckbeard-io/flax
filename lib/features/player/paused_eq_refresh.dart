import 'dart:async';

/// Makes mpv reprocess what it has buffered when the EQ changed while paused.
///
/// mpv filters audio ahead of playing it, and a new filter chain applies only
/// to what is decoded after it. A pause keeps about 200 ms of filtered audio,
/// so an EQ change made meanwhile was heard late: resuming on a DAC that came
/// back after sleep played that long with the speakers' flat EQ, far louder
/// than the DAC's own curve. Seeking to the current position drops the buffer
/// and fills it again through the new chain. Issue #226.
///
/// Done as playback starts rather than on each change, so moving sliders while
/// paused does not seek every time.
class PausedEqRefresh {
  PausedEqRefresh({this.timeout = const Duration(milliseconds: 300)});

  /// How long starting may wait for the seek, which takes a few milliseconds.
  /// A stream that cannot seek never reports it done.
  final Duration timeout;

  bool _stale = false;

  /// Whether the buffer may hold audio filtered by an earlier EQ.
  bool get isStale => _stale;

  /// The EQ is about to be written to mpv.
  void eqChanging({required bool playing}) {
    if (!playing) _stale = true;
  }

  /// mpv is about to load something else, which empties the buffer.
  void bufferDropped() => _stale = false;

  /// Refreshes the buffer if it needs it, and returns once playing is safe.
  /// Never throws: a refresh that fails must not stop playback.
  Future<void> beforePlaying({
    required Future<void> Function() seekToCurrent,
    required Stream<void> seekCompleted,
  }) async {
    if (!_stale) return;
    _stale = false;
    final done = Completer<void>();
    // Listening before the seek: it can finish before the call returns.
    final sub = seekCompleted.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      await seekToCurrent()
          .then((_) => done.future)
          .timeout(timeout, onTimeout: () {});
    } catch (_) {
      // Nothing loaded, or the stream cannot seek. Play what there is.
    } finally {
      unawaited(sub.cancel());
    }
  }
}
