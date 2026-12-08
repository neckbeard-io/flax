import 'package:audio_session/audio_session.dart';

/// What the player should do about an audio focus change.
enum AudioFocusAction { none, pause, resume }

/// Decides what to do when another app takes or returns audio focus.
///
/// The Assistant, a phone call or a spoken message takes focus for a while
/// (`pause`): flax pauses and plays again once it is returned. It used to
/// pause and stay paused. Navigation prompts allow ducking (`duck`), which
/// Android does by lowering flax's volume itself. Another music app taking
/// over for good (`unknown`) pauses with nothing to come back to.
///
/// Playing counts from the moment focus is granted ([starting]), not from
/// when mpv reports it. Android Auto takes focus a few milliseconds after
/// telling flax to play on connect; that loss used to land before mpv said it
/// was playing, so it was ignored and flax played on holding no focus.
/// Behind a call nothing then stopped it, and when the call ended it played
/// out loud.
class AudioFocusPolicy {
  bool _resumePending = false;
  bool _starting = false;

  /// Focus was granted to start playing, and mpv has not said it is yet.
  void starting() => _starting = true;

  /// mpv reported playing.
  void started() => _starting = false;

  AudioFocusAction onInterruption(
    AudioInterruptionEvent event, {
    required bool isPlaying,
  }) {
    if (!event.begin) {
      if (event.type != AudioInterruptionType.pause || !_resumePending) {
        return AudioFocusAction.none;
      }
      _resumePending = false;
      return AudioFocusAction.resume;
    }
    if (event.type == AudioInterruptionType.duck) return AudioFocusAction.none;

    final playing = isPlaying || _starting;
    _starting = false;
    if (event.type == AudioInterruptionType.unknown) {
      _resumePending = false;
      return playing ? AudioFocusAction.pause : AudioFocusAction.none;
    }
    if (!playing) return AudioFocusAction.none;
    _resumePending = true;
    return AudioFocusAction.pause;
  }

  /// Someone played or paused on purpose during the interruption: whatever
  /// they chose stands when it ends.
  void cancel() {
    _resumePending = false;
    _starting = false;
  }
}

/// Asks for audio focus through [setActive], `AudioSession.setActive`, and
/// says whether flax may play.
///
/// Android refuses focus while a call holds it. Playing anyway put music
/// under a video call, and with no focus held nothing ever paused it: not the
/// call ending, not Android Auto disconnecting. In the car it was silent too,
/// since Android Auto only plays the app that holds focus.
///
/// audio_session keeps a refused request and reports every later one granted
/// without asking Android, so one refusal lasted until the process died. The
/// request is abandoned here so the next play really asks.
Future<bool> requestAudioFocus(
  Future<bool> Function(bool active) setActive,
) async {
  if (await setActive(true)) return true;
  await setActive(false);
  return false;
}
