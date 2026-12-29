import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_session/audio_session.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart' as mpv;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flax/core/logging/app_logger.dart';
import 'package:flax/core/providers/app_in_use_provider.dart';
import 'package:flax/core/logging/playback_trace.dart';
import 'package:flax/features/player/audio_focus_policy.dart';
import 'package:flax/features/player/queue_advance.dart';
import 'package:flax/core/providers/connectivity_provider.dart';
import 'package:flax/core/providers/library_provider.dart';
import 'package:flax/core/providers/offline_mode_provider.dart';
import 'package:flax/core/providers/server_provider.dart';
import 'package:flax/domain/enums.dart';
import 'package:flax/domain/models/play_queue.dart';
import 'package:flax/domain/models/song.dart';
import 'package:flax/domain/repositories/library_repository.dart';
import 'package:flax/features/player/auto_cache.dart';
import 'package:flax/features/player/gapless_probe.dart';
import 'package:flax/features/player/stream_certificate_hook.dart';
import 'package:flax/features/player/mpv_queue_map.dart';
import 'package:flax/features/player/paused_eq_refresh.dart';
import 'package:flax/features/player/pending_start.dart';
import 'package:flax/features/player/queue_restore_policy.dart';
import 'package:flax/features/player/transport_intent.dart';
import 'package:flax/features/settings/audio_output_settings.dart';
import 'package:flax/features/settings/device_eq_provider.dart';
import 'package:flax/features/settings/equalizer_screen.dart';
import 'package:flax/features/settings/playback_settings.dart';
import 'package:flax/features/settings/queue_settings.dart';
import 'package:flax/features/settings/scrobble_settings.dart';
import 'package:flax/services/audio/audio_handler_provider.dart';
import 'package:flax/services/audio/flax_audio_handler.dart';
import 'package:flax/services/autoeq/autoeq_profile.dart';
import 'package:flax/services/autoeq/autoeq_provider.dart';
import 'package:flax/services/cache/audio_cache_service.dart';
import 'package:flax/services/platform/now_playing_service.dart';
import 'package:flax/services/scrobble/scrobble_sync_service.dart';
import 'package:flax/services/transcoding/transcoding_service.dart';
import 'package:flax/shared/async/coalescing_runner.dart';
import 'package:flax/shared/audio/eq_filter.dart';
import 'package:flax/shared/audio/output_trace.dart';

class PlayerState {
  final Song? currentSong;
  final List<Song> queue;
  final int queueIndex;
  final bool isPlaying;
  final Duration position;
  final Duration duration;

  /// Fader position, 0.0 (silent) to 1.0 (unity gain). This is *not* a linear
  /// amplitude multiplier — see [PlayerNotifier.faderToMpvVolume].
  final double volume;
  final bool muted;
  final bool shuffle;
  final RepeatMode repeatMode;
  final bool buffering;

  /// Transcoding the server applies to the queue's streamed tracks, or null
  /// when they stream at original quality. A track played from its download is
  /// not streamed, so this does not describe it — see [playingTranscode].
  final TranscodeParameters? activeTranscode;

  /// Human-readable error if playback was prevented (e.g. streaming disabled).
  final String? playbackError;

  /// Format of the downloaded file the current track plays from — its
  /// extension, such as `flac` or `opus` — or null while it streams.
  ///
  /// This is the file mpv was given, not whether one exists: a track
  /// downloaded after mpv was handed its stream keeps streaming.
  final String? cachedFormat;

  const PlayerState({
    this.currentSong,
    this.queue = const [],
    this.queueIndex = 0,
    this.isPlaying = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.volume = 1.0,
    this.muted = false,
    this.shuffle = false,
    this.repeatMode = RepeatMode.off,
    this.buffering = false,
    this.activeTranscode,
    this.playbackError,
    this.cachedFormat,
  });

  /// Attenuation the current fader position corresponds to, in dB, or null at
  /// the very bottom of the fader (true silence, which has no finite dB value).
  double? get volumeDb => volume <= 0 ? null : PlayerNotifier.faderToDb(volume);

  /// Whether the current track plays from a downloaded file.
  bool get isPlayingCached => cachedFormat != null;

  /// How the current track is converted on its way to the speaker, or null
  /// when it plays as the original.
  ///
  /// A download was fetched at the download quality, so the stream setting
  /// does not apply to it; its own format says whether it was converted.
  /// Showing [activeTranscode] for every track put a cellular OPUS badge on
  /// downloaded FLAC.
  TranscodeParameters? get playingTranscode {
    final format = cachedFormat;
    if (format == null) return activeTranscode;
    final suffix = currentSong?.suffix?.toLowerCase();
    if (suffix == null || suffix.isEmpty || suffix == format) return null;
    return TranscodeParameters.downloaded(format);
  }

  PlayerState copyWith({
    Song? currentSong,
    List<Song>? queue,
    int? queueIndex,
    bool? isPlaying,
    Duration? position,
    Duration? duration,
    double? volume,
    bool? muted,
    bool? shuffle,
    RepeatMode? repeatMode,
    bool? buffering,
    TranscodeParameters? activeTranscode,
    bool clearActiveTranscode = false,
    String? playbackError,
    bool clearPlaybackError = false,
    String? cachedFormat,
    bool clearCachedFormat = false,
  }) {
    return PlayerState(
      currentSong: currentSong ?? this.currentSong,
      queue: queue ?? this.queue,
      queueIndex: queueIndex ?? this.queueIndex,
      isPlaying: isPlaying ?? this.isPlaying,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      volume: volume ?? this.volume,
      muted: muted ?? this.muted,
      shuffle: shuffle ?? this.shuffle,
      repeatMode: repeatMode ?? this.repeatMode,
      buffering: buffering ?? this.buffering,
      activeTranscode: clearActiveTranscode
          ? null
          : (activeTranscode ?? this.activeTranscode),
      playbackError: clearPlaybackError
          ? null
          : (playbackError ?? this.playbackError),
      cachedFormat: clearCachedFormat
          ? null
          : (cachedFormat ?? this.cachedFormat),
    );
  }
}

final playerProvider = StateNotifierProvider<PlayerNotifier, PlayerState>((
  ref,
) {
  // No ref.onDispose here: StateNotifierProvider already disposes the notifier
  // it is given, so adding one disposed it twice and threw "Tried to use
  // PlayerNotifier after dispose was called". Invisible in the app, where this
  // provider lives for the whole session and is never disposed — it only
  // surfaces under test, where scopes come and go.
  return PlayerNotifier(ref);
});

class PlayerNotifier extends StateNotifier<PlayerState> {
  final Ref _ref;
  final mpv.Player _player;
  final NowPlayingService _nowPlaying;
  final List<StreamSubscription<dynamic>> _subs = [];
  String? _lastNowPlayingSongId;

  /// Track already announced to the server as playing, and track whose play has
  /// already been recorded. Held separately because the two happen at different
  /// moments and only the second one counts as a listen.
  String? _scrobbleAnnouncedId;
  String? _scrobbleSubmittedId;
  Timer? _saveQueueTimer;
  int _lastSavedPositionSec = -1;
  ProviderSubscription<EqState>? _eqSub;
  ProviderSubscription<AutoEqState>? _autoEqSub;
  ProviderSubscription<EqEngine>? _eqEngineSub;
  ProviderSubscription<PlaybackSettings>? _playbackSub;
  ProviderSubscription<AudioOutputSettings>? _audioOutputSub;
  ProviderSubscription<AsyncValue<Set<String>>>? _downloadsSub;

  /// Fade attenuation last pushed to mpv, so the ramp only re-applies when it
  /// has actually moved.
  double _lastAppliedFadeDb = 0;

  /// Output gain last pushed to mpv, so an unchanged value is not rewritten.
  double? _lastAppliedGainDb;

  /// The EQ curve, playback settings and output settings last pushed to mpv,
  /// so values re-announced unchanged are not rewritten mid-track.
  String? _lastAppliedEq;
  final _eqTrace = EqWriteTrace(PlaybackTrace.record);
  String? _lastAppliedPlayback;
  String? _lastAppliedOutput;

  /// Which queue entries are loaded into mpv's playlist, and in which slots.
  /// Gapless needs the queue to live in mpv rather than being fed one file at a
  /// time, and this is how we know whether what mpv holds still matches
  /// [PlayerState.queue] — and which song an mpv index names, since songs that
  /// cannot be played offline are left out of the playlist.
  MpvQueueMap _mpvMap = MpvQueueMap.empty;
  final _audioFocus = AudioFocusPolicy();
  final _pausedEqRefresh = PausedEqRefresh();

  /// The latest play or pause asked for, so a queue opened paused can tell
  /// whether a play arrived while it loaded. See [_openAt].
  final _intent = TransportIntent();

  /// Counts requests to play or to load a queue. The server's queue arrives
  /// late, and if this moved while it was on its way it stands down rather
  /// than reload mpv paused under music that just started.
  int _playRequests = 0;

  /// Android Auto's play waits for the saved queue before it reaches [play].
  /// Counting it on arrival keeps a late server queue from replacing the
  /// queue it is about to start.
  void notePlayRequested() => _playRequests++;
  GaplessProbe? _probe;

  PlayerNotifier(this._ref)
    : _player = mpv.Player(),
      _nowPlaying = _ref.read(nowPlayingServiceProvider),
      super(const PlayerState()) {
    _initCertificateChecks();
    _initProbe();
    _initStreams();
    _initAudioSessionListeners();
    _initMediaKeys();
    _initEqListener();
    _initPlaybackSettings();
    _initAudioOutputSettings();
    _initDownloadListener();
    _restoreVolume();
    _restored = _restorePlayQueue().catchError((Object e) {
      AppLogger.w('Player', 'Queue restore failed: $e');
    });
    addListener(
      (state) => _autoCache.update(state.currentSong, playing: state.isPlaying),
      fireImmediately: false,
    );
    addListener(_publishPlaying, fireImmediately: false);
  }

  bool _publishedPlaying = false;

  /// Tells background work whether music is playing, without it having to
  /// create the player to ask. Deferred, as a listener may run while another
  /// provider is building.
  void _publishPlaying(PlayerState state) {
    final playing = state.isPlaying;
    if (playing == _publishedPlaying) return;
    _publishedPlaying = playing;
    scheduleMicrotask(() {
      if (mounted) _ref.read(playbackActiveProvider.notifier).state = playing;
    });
  }

  /// Saves streamed tracks to the rolling cache once they actually play.
  late final _autoCache = AutoCacheTrigger(
    enabled: () async =>
        (await _ref.read(audioCacheConfigProvider.notifier).loaded)
            .autoCacheStreamed,
    // Asked once as a track starts playing, which is also when it counts as
    // used: the auto-cache removes the longest unplayed first.
    isCached: (song) {
      final path = _findCachedSongPath(song);
      if (path != null) AudioCacheService.touchCachedSongSync(path);
      return path != null;
    },
    cache: (song) =>
        _ref.read(audioCacheServiceProvider).cacheSong(song, isPinned: false),
  );

  late final Future<void> _restored;

  /// Waits, briefly, for the saved queue to be put back.
  ///
  /// A play request — Android Auto resuming on reconnect, a media button — can
  /// arrive while the restore is still running. Acting on it then either
  /// started something else, because there was nothing to resume yet, or had
  /// the restore reload the queue under the track that had just started.
  Future<void> waitForRestore() => _restored.timeout(
    const Duration(seconds: 2),
    onTimeout: () =>
        PlaybackTrace.record('waited 2s for the restore; going ahead'),
  );

  late final _certificates = StreamCertificateHook(
    server: () => _ref.read(activeServerProvider),
    openFilename: () => _player.getRawProperty('stream-open-filename'),
    skipCheck: () =>
        _player.setRawProperty('file-local-options/tls-verify', 'no'),
    resume: _player.continueHook,
  );

  /// Checks stream certificates, except where the server trusts the host.
  ///
  /// First of all, because the hook has to be registered before anything is
  /// loaded. The timeout lets mpv carry on if an answer never comes.
  void _initCertificateChecks() {
    _player.setTlsVerify(true);
    _player.registerHook(mpv.Hook.load, timeout: const Duration(seconds: 5));
    _subs.add(
      _player.stream.hook.listen((event) async {
        if (event.hook == mpv.Hook.load) await _applyPendingStart();
        await _certificates.handle(event);
      }),
    );
  }

  /// Where a resumed track opens. See [PendingStart].
  final _pendingStart = PendingStart();

  /// Opens the file mpv is loading at the armed position, if it is the armed
  /// file. Never throws: the hook has to be answered either way.
  Future<void> _applyPendingStart() async {
    if (!_pendingStart.isArmed) return;
    try {
      final file = await _player.getRawProperty('stream-open-filename');
      final start = _pendingStart.take(file);
      if (start == null) return;
      await _player.setRawProperty(
        'file-local-options/start',
        mpvStartOption(start),
      );
      PlaybackTrace.record(
        'opening the track at ${formatTracePosition(start)}',
      );
    } catch (e) {
      AppLogger.w('Player', 'Could not set the start position: $e');
    }
  }

  /// Starts the track-boundary instrumentation, when asked for.
  ///
  /// Before the stream subscriptions, so the probe sees the first transition
  /// rather than joining halfway through it. Raising mpv's own log level is
  /// part of the same opt-in: at debug it is far too chatty to leave on.
  void _initProbe() {
    if (!gaplessProbeEnabled) return;
    _player.setLogLevel(mpv.LogLevel.debug);
    _probe = GaplessProbe(_player)..start();
  }

  void _initMediaKeys() {
    _nowPlaying.onPlay = () => play(source: 'system media controls');
    _nowPlaying.onPause = () => pause(source: 'system media controls');
    _nowPlaying.onTogglePlayPause = () => togglePlayPause();
    _nowPlaying.onNext = () => next();
    _nowPlaying.onPrevious = () => previous();
    _nowPlaying.onSeek = (pos) => seek(pos);
  }

  FlaxAudioHandler? get _audioHandler => _ref.read(audioHandlerProvider);

  void _initStreams() {
    _subs.add(
      _player.stream.playing.listen((playing) {
        // The trace records what was asked for; this is whether it took.
        PlaybackTrace.record(playing ? 'mpv playing' : 'mpv paused');
        if (playing) _audioFocus.started();
        if (mounted) {
          state = state.copyWith(
            isPlaying: playing,
            clearPlaybackError: playing,
          );
          _nowPlaying.updatePlaybackState(
            position: state.position,
            isPlaying: playing,
          );
          _audioHandler?.updateFromPlayerState(state);
          // Driven off playback actually starting rather than off the calls that
          // load a track, so a queue restored at launch — which opens its track
          // paused and never goes through _playIndex — still announces itself
          // when you press play.
          if (playing) _announceNowPlaying();
        }
      }),
    );
    _subs.add(
      _player.stream.position.listen((pos) {
        if (mounted) {
          state = state.copyWith(
            position: pos,
            clearPlaybackError: state.playbackError != null,
          );
          _maybeSubmitScrobble(pos);
          _updateFadeGain();
          // Save queue position every 10 seconds of playback change
          final currentSec = pos.inSeconds;
          if ((currentSec - _lastSavedPositionSec).abs() >= 10) {
            _lastSavedPositionSec = currentSec;
            _debounceSaveQueue();
          }
        }
      }),
    );
    _subs.add(
      _player.stream.duration.listen((dur) {
        if (mounted) state = state.copyWith(duration: dur);
      }),
    );
    _subs.add(
      _player.stream.buffering.listen((buf) {
        if (mounted) state = state.copyWith(buffering: buf);
      }),
    );
    _subs.add(
      _player.stream.completed.listen((completed) {
        if (mounted && completed) {
          _onTrackCompleted();
        }
      }),
    );
    // How a gapless advance reaches us: mpv moves to the next playlist entry on
    // its own, and nothing else reports it.
    _subs.add(
      _player.stream.playlist.listen((playlist) {
        if (mounted) _onMpvPlaylistIndex(playlist.index);
      }),
    );
    _subs.add(
      _player.stream.audioDevices.listen((devices) {
        if (devices.isNotEmpty) {
          _ref.read(audioDevicesProvider.notifier).state = devices;
        }
      }),
    );
    _subs.add(
      _player.stream.error.listen((err) {
        AppLogger.e('Player', 'mpv error: ${err.message}');
        PlaybackTrace.record('mpv error: ${err.message}');
        if (mounted) {
          // If playback is active and streaming normally, transient warnings
          // (such as demuxer warnings, background prefetch TLS notices, etc.)
          // should not clobber UI playback state or overwrite the codec/bitrate line.
          if (!state.isPlaying) {
            state = state.copyWith(
              isPlaying: false,
              playbackError: err.message,
            );
          }
        }
      }),
    );
  }

  void _initAudioSessionListeners() {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    _initAudioSessionListenersAsync();
  }

  Future<void> _initAudioSessionListenersAsync() async {
    try {
      final session = await AudioSession.instance;
      _subs.add(
        session.becomingNoisyEventStream.listen((_) {
          PlaybackTrace.record(
            'audio becoming noisy (output disconnected), playing=${state.isPlaying}',
          );
          if (state.isPlaying) {
            pause(source: 'audio becoming noisy');
          }
        }),
      );
      _subs.add(
        session.interruptionEventStream.listen((event) {
          final action = _audioFocus.onInterruption(
            event,
            isPlaying: state.isPlaying,
          );
          PlaybackTrace.record(
            'audio focus ${event.begin ? 'lost' : 'returned'} '
            '(${event.type.name}), playing=${state.isPlaying}: ${action.name}',
          );
          switch (action) {
            case AudioFocusAction.pause:
              _pause('audio focus lost');
            case AudioFocusAction.resume:
              _play('audio focus returned');
            case AudioFocusAction.none:
              break;
          }
        }),
      );
    } catch (e) {
      AppLogger.w('Player', 'Failed to initialize AudioSession listeners: $e');
    }
  }

  void _onTrackCompleted() {
    PlaybackTrace.record(
      'track ended at ${state.queueIndex + 1}/${state.queue.length}, '
      'mpv in sync=$_mpvQueueInSync, repeat=${state.repeatMode.name}',
    );
    if (state.repeatMode == RepeatMode.one) {
      // A second time through is a second listen, so this play has to be able
      // to be recorded again.
      _resetScrobble();
      seek(Duration.zero);
      play();
      return;
    }
    // Mid-queue, mpv advances by itself now that it holds the whole playlist,
    // and _onMpvPlaylistIndex picks that up. Calling next() here as well would
    // skip a track on every boundary. Only the end of the queue is ours.
    if (_mpvQueueInSync &&
        state.queueIndex < state.queue.length - 1 &&
        !_mpvMap.isLastEntry(state.queueIndex)) {
      return;
    }
    // Offline, songs that are not downloaded never reach mpv. The next song
    // that can play is where to go, and the queue has only run out once none
    // is left. Going to the very next song threw "not available offline"
    // into a future nobody awaited, and playback stopped mid-queue.
    final from = state.queueIndex + 1;
    final index = nextPlayableIndex(
      state.queue,
      from,
      _canPlay,
      wrap: state.repeatMode == RepeatMode.all,
    );
    if (index == null) {
      PlaybackTrace.record('queue finished: nothing after this can play');
      _onQueueFinished();
      return;
    }
    if (index != from) {
      PlaybackTrace.record(
        'skipping to track ${index + 1}: the songs between cannot play',
      );
    }
    _playIndex(index).catchError((Object e) {
      PlaybackTrace.record('could not play track ${index + 1}: $e');
    });
  }

  /// Whether [song] can be played right now: downloaded, or streamable.
  bool _canPlay(Song song) =>
      _findCachedSongPath(song) != null ||
      (!_ref.read(isOfflineModeProvider) &&
          _ref.read(subsonicClientProvider) != null);

  /// The queue ran out with repeat off.
  ///
  /// This used to do nothing, which left mpv wherever its `keep-open` policy
  /// had parked it: paused on the last frame with `eof-reached` set. That is
  /// not an ordinary paused state, and picking another album afterwards
  /// loaded it without starting playback — the album appeared merely queued
  /// and needed a manual press of play, while the same action from a fresh
  /// start played immediately.
  ///
  /// Rewinding clears `eof-reached`, so the transport ends up somewhere both
  /// the play button and the next `open()` behave normally.
  Future<void> _onQueueFinished() async {
    try {
      await _player.seek(Duration.zero);
      await _player.pause();
    } catch (e) {
      AppLogger.w('Player', 'Queue-finished reset failed: $e');
    }
    if (!mounted) return;
    state = state.copyWith(position: Duration.zero, isPlaying: false);
  }

  Future<List<ConnectivityResult>> _getConnectivity() async {
    try {
      return await readCurrentConnectivity(_ref);
    } catch (_) {
      return [ConnectivityResult.wifi];
    }
  }

  TranscodeParameters? _resolveTranscode(
    List<ConnectivityResult> connectivity,
  ) {
    final server = _ref.read(activeServerProvider);
    if (server == null) return null;
    try {
      return TranscodingService.resolveStreamParameters(
        server: server,
        connectivity: connectivity,
      );
    } on StreamingDisabledException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  String? _findCachedSongPath(Song song) {
    if (song.localPath != null && File(song.localPath!).existsSync()) {
      return song.localPath;
    }
    final resolved = AudioCacheService.findCachedSongPathSync(
      song.serverId,
      song.id,
      song.suffix,
    );
    if (resolved != null && resolved != song.localPath) {
      _ref
          .read(libraryDaoProvider)
          .updateSongDownload(
            song.serverId,
            song.id,
            localPath: resolved,
            state: DownloadState.complete,
          );
    } else if (resolved == null &&
        song.downloadState == DownloadState.complete &&
        AudioCacheService.canTrustMissingFiles) {
      _ref
          .read(libraryDaoProvider)
          .updateSongDownload(
            song.serverId,
            song.id,
            localPath: null,
            state: DownloadState.none,
          );
    }
    return resolved;
  }

  bool _isSongCached(Song? song) {
    if (song == null) return false;
    return _findCachedSongPath(song) != null;
  }

  /// Where mpv should read [song] from: its download when there is one,
  /// otherwise the server. `file` is the download, or null for a stream.
  ({Uri uri, String? file}) _sourceOf(
    Song song, [
    TranscodeParameters? transcode,
  ]) {
    final cachedPath = _findCachedSongPath(song);
    if (cachedPath != null) {
      return (uri: Uri.file(cachedPath), file: cachedPath);
    }
    final isOffline = _ref.read(isOfflineModeProvider);
    if (isOffline) {
      throw Exception('Song "${song.title}" is not available offline');
    }
    final client = _ref.read(subsonicClientProvider);
    if (client == null) {
      throw Exception('No server connected');
    }
    final uri = client.getStreamUri(
      song.id,
      maxBitRate: transcode?.maxBitRate,
      format: transcode?.format,
    );
    return (uri: uri, file: null);
  }

  /// The format of a downloaded [file]: its extension, lowercased.
  static String? _formatOf(String? file) {
    if (file == null) return null;
    final name = file.substring(file.lastIndexOf(RegExp(r'[/\\]')) + 1);
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }

  // ── The queue, as mpv holds it ─────────────────────────────────────
  //
  // The whole queue is loaded into mpv's playlist rather than fed to it one
  // file at a time. That is what makes gapless possible at all: mpv can only
  // prefetch, and hand one track's decoder to the next, across entries of a
  // playlist it already holds. Feeding it a file at a time meant every
  // boundary was a Dart round trip and a fresh network open — a gap by
  // construction, whatever `--gapless-audio` was set to.
  //
  // [PlayerState.queue] stays the source of truth for the UI; [_mpvMap]
  // records what mpv was actually given, so the two can be checked against
  // each other before an index from mpv is believed.

  /// Whether mpv's playlist still holds exactly the queue we think it does.
  bool get _mpvQueueInSync => _mpvMap.matches(state.queue);

  /// Loads [songs] into mpv as one playlist, starting at [index].
  ///
  /// `openAll(play: true)` already asks mpv to unpause, but the follow-up
  /// [Player.play] is deliberate rather than redundant: it is documented as
  /// idempotent, and it makes "start playing" hold even when the player was
  /// parked somewhere unusual beforehand — the end-of-queue case being the one
  /// that actually bit. Cheap insurance against a load that lands paused.
  /// Returns whether anything was handed to mpv.
  Future<bool> _openQueue(
    List<Song> songs,
    int index, {
    required bool play,
    bool Function()? standDown,
    Duration startAt = Duration.zero,
  }) async {
    final connectivity = await _getConnectivity();
    TranscodeParameters? transcode;
    try {
      transcode = _resolveTranscode(connectivity);
    } on StreamingDisabledException catch (e) {
      if (!mounted) return false;
      state = state.copyWith(
        queue: songs,
        queueIndex: index,
        currentSong: songs.isNotEmpty && index < songs.length
            ? songs[index]
            : null,
        isPlaying: false,
        clearActiveTranscode: true,
        playbackError: e.message,
      );
      AppLogger.w('Player', 'Streaming disabled: ${e.message}');
      return false;
    }

    final currentSong = songs.isNotEmpty && index < songs.length
        ? songs[index]
        : null;

    final medias = <mpv.Media>[];
    final positions = <int>[];
    final files = <String?>[];
    for (var i = 0; i < songs.length; i++) {
      final song = songs[i];
      try {
        final source = _sourceOf(song, transcode);
        medias.add(mpv.Media(source.uri.toString()));
        positions.add(i);
        files.add(source.file);
      } catch (e) {
        if (song.id == currentSong?.id && play) {
          rethrow;
        }
      }
    }

    if (medias.isEmpty) {
      if (mounted) {
        state = state.copyWith(
          queue: songs,
          queueIndex: index,
          currentSong: currentSong,
          isPlaying: false,
          clearCachedFormat: true,
        );
      }
      return false;
    }

    // Asked before the load, which starts playing by itself when told to.
    final intentMark = _intent.mark();
    final start = play && await _requestAudioFocus();

    // Loading replaces the whole playlist, so it waits for any edit of the
    // old one to finish rather than land in the middle of it.
    final loaded = await _editPlaylist(() async {
      // Before [_mpvMap] changes: it describes what mpv was given. Set first,
      // a stood-down server queue left it naming a queue mpv never got, and
      // the next play unpaused the old queue under the new one's title.
      if (standDown?.call() ?? false) {
        PlaybackTrace.record('server queue stood down: playback was requested');
        return false;
      }
      _mpvMap = MpvQueueMap.of(songs, positions, files);

      if (mounted) {
        final format = _formatOf(_mpvMap.fileOf(index));
        state = state.copyWith(
          activeTranscode: transcode,
          clearActiveTranscode: transcode == null,
          clearPlaybackError: true,
          cachedFormat: format,
          clearCachedFormat: format == null,
        );
      }
      // An mpv slot, not a queue index: songs that could not be handed to mpv
      // leave gaps, so the two diverge after the first one.
      final targetIndex = _mpvMap.startIndexFor(index);
      if (startAt > Duration.zero) {
        _pendingStart.arm(medias[targetIndex].uri, startAt);
      } else {
        _pendingStart.clear();
      }
      _pausedEqRefresh.bufferDropped();
      await _player.openAll(medias, play: start, index: targetIndex);
      return true;
    });
    if (!loaded) return false;
    if (start) {
      // The load unpauses mpv as it finishes, over a pause that came while it
      // ran: losing audio focus to a call, say.
      if (_intent.pauseRequestedSince(intentMark)) {
        await _player.pause();
      } else {
        await _player.play();
      }
    }

    return true;
  }

  /// Loads [songs] at [index], positioned at [position], then plays if [play].
  ///
  /// The order is what a resume sounds like. A seek sent while mpv is still
  /// opening the file is dropped, so this used to be "play, wait 300 ms, seek"
  /// — audibly starting the track from the top before jumping to where it was
  /// left. Loading paused, seeking once mpv reports the file loaded, and only
  /// then unpausing makes the saved position the first thing heard.
  ///
  /// The wait for the load gave up after 3s, though, and a stream slower than
  /// that to open lost its seek and started from the top. The position is now
  /// handed to mpv as it opens the file ([PendingStart]); the seek is only the
  /// fallback for a load the hook did not see.
  Future<void> _openAt(
    List<Song> songs,
    int index,
    Duration position, {
    required bool play,
    bool Function()? standDown,
  }) async {
    // A load opens paused and writes mpv's pause only once every entry is in,
    // so a play that arrives meanwhile is undone by it. Played after the load
    // instead — see [TransportIntent].
    final intentMark = _intent.mark();
    // mpv's start-file sets buffering and file-loaded clears it, so the first
    // "not buffering" after the load is issued means the file is open. That
    // holds even when the same track is reopened, where the duration does not
    // change and so cannot be waited on.
    final loaded = position > Duration.zero
        ? _player.stream.buffering
              .firstWhere((buffering) => !buffering)
              .timeout(const Duration(seconds: 3), onTimeout: () => false)
              .catchError((Object _) => false)
        : null;
    final opened = await _openQueue(
      songs,
      index,
      play: false,
      standDown: standDown,
      startAt: position,
    );
    if (!opened) return;
    if (loaded != null) {
      await loaded;
      // The load hook normally opens the file at [position] already. Still
      // armed means it never saw this file, so fall back to seeking.
      if (_pendingStart.isArmed) {
        _pendingStart.clear();
        PlaybackTrace.record(
          'start position not applied on load; seeking to '
          '${formatTracePosition(position)}',
        );
        await _player.seek(position);
      }
    }
    if (play) {
      await _startPlayback();
    } else if (_intent.playRequestedSince(intentMark)) {
      PlaybackTrace.record('play requested during load; starting now');
      await _startPlayback();
    }
  }

  /// Whether flax may start playing: false while another app, such as a call,
  /// holds audio focus. See [requestAudioFocus].
  Future<bool> _requestAudioFocus() async {
    if (!Platform.isAndroid && !Platform.isIOS) return true;
    try {
      final session = await AudioSession.instance;
      if (await requestAudioFocus(session.setActive)) {
        _audioFocus.starting();
        return true;
      }
      PlaybackTrace.record('audio focus refused; staying paused');
      return false;
    } catch (e) {
      AppLogger.w('Player', 'Failed to activate AudioSession: $e');
      return true;
    }
  }

  Future<void> _startPlayback() async {
    final intentMark = _intent.mark();
    if (!await _requestAudioFocus()) return;
    // Focus lost, or a pause, while it was being asked for.
    if (_intent.pauseRequestedSince(intentMark)) return;
    if (!state.isPlaying && _pausedEqRefresh.isStale) {
      PlaybackTrace.record('EQ changed while paused; refreshing the buffer');
      await _pausedEqRefresh.beforePlaying(
        seekToCurrent: () =>
            _player.seek(Duration.zero, relative: true, exact: true),
        seekCompleted: _player.stream.seekCompleted,
      );
      if (_intent.pauseRequestedSince(intentMark)) return;
    }
    await _player.play();
  }

  /// mpv moved to another entry by itself, which is what a gapless advance
  /// looks like from here — there is no call of ours to hang the state change
  /// off, so the playlist is the only thing that knows.
  void _onMpvPlaylistIndex(int mpvIndex) {
    // An index is only meaningful while mpv holds the queue we think it does;
    // mid-reload the two disagree and the index would name the wrong song.
    if (!_mpvQueueInSync) return;
    final index = _mpvMap.queueIndexAt(mpvIndex);
    if (index == null || index >= state.queue.length) return;
    if (index == state.queueIndex) return;

    final song = state.queue[index];
    final format = _formatOf(_mpvMap.fileOf(index));
    _resetScrobble();
    state = state.copyWith(
      queueIndex: index,
      currentSong: song,
      cachedFormat: format,
      clearCachedFormat: format == null,
      clearPlaybackError: true,
    );
    _updateNowPlayingForSong(song);
    // ReplayGain is per track, so the output gain has to be recomputed for the
    // track mpv just moved to.
    _applyVolumeGain();
    _debounceSaveQueue();
  }

  Future<void> _playIndex(int index) async {
    if (index < 0 || index >= state.queue.length) return;
    notePlayRequested();
    final song = state.queue[index];
    // A jump inside the playlist mpv already holds, rather than a fresh load:
    // reloading would throw away the prefetched next entry every time someone
    // pressed skip. Except when mpv would stream a song that has been
    // downloaded since — earlier entries are never swapped for their files
    // (see [_playDownloadsFromDisk]) — where the reload picks up the file.
    var slot = _mpvQueueInSync ? _mpvMap.mpvIndexOf(index) : null;
    if (slot != null &&
        _mpvMap.fileOf(index) == null &&
        _findCachedSongPath(song) != null) {
      slot = null;
    }
    final format = _formatOf(
      slot != null ? _mpvMap.fileOf(index) : _findCachedSongPath(song),
    );
    _resetScrobble();
    state = state.copyWith(
      currentSong: song,
      queueIndex: index,
      cachedFormat: format,
      clearCachedFormat: format == null,
      clearPlaybackError: true,
    );
    if (slot != null) {
      _pausedEqRefresh.bufferDropped();
      await _player.jump(slot);
      await _startPlayback();
    } else {
      await _openQueue(state.queue, index, play: true);
    }
    _updateNowPlayingForSong(song);
    _applyVolumeGain();
    _debounceSaveQueue();
  }

  Future<void> playSong(Song song, {List<Song>? queue, int? index}) async {
    notePlayRequested();
    final newQueue = queue ?? [song];
    final newIndex = index ?? 0;
    _resetScrobble();
    state = state.copyWith(
      queue: newQueue,
      queueIndex: newIndex,
      currentSong: newQueue[newIndex],
    );
    await _openQueue(newQueue, newIndex, play: true);
    _updateNowPlayingForSong(newQueue[newIndex]);
    _applyVolumeGain();
    _debounceSaveQueue();
  }

  void _updateNowPlayingForSong(
    Song song, {
    bool? isPlaying,
    Duration? position,
  }) {
    if (song.id == _lastNowPlayingSongId &&
        isPlaying == null &&
        position == null) {
      return;
    }
    _lastNowPlayingSongId = song.id;

    String? artUrl;
    try {
      final client = _ref.read(subsonicClientProvider);
      if (client != null && song.coverArtId != null) {
        artUrl = client.getCoverArtUri(song.coverArtId!, size: 300).toString();
      }
    } catch (_) {}

    _nowPlaying.updateNowPlaying(
      song: song,
      position: position ?? Duration.zero,
      duration: Duration(seconds: song.duration),
      isPlaying: isPlaying ?? true,
      artUrl: artUrl,
    );
    _audioHandler?.updateFromPlayerState(state);
  }

  // ── Scrobbling ─────────────────────────────────────────────────────
  //
  // Reporting plays back to the server, which is the only thing that moves its
  // play counts and play dates — streaming a file does not. Without this,
  // Recently Played and Most Played stay frozen at whatever another client last
  // reported, however much you listen here.
  //
  // Both calls are fire-and-forget. A server that is slow, offline, or refuses
  // the request must never stall or interrupt playback, so failures are logged
  // and dropped.

  /// Forgets what has been reported for the playing track.
  ///
  /// Called when a different track is loaded, and when repeat-one restarts the
  /// same one — the second time through is a second listen, and the id guards
  /// alone would swallow it.
  void _resetScrobble() {
    _scrobbleAnnouncedId = null;
    _scrobbleSubmittedId = null;
  }

  /// Tells the server what is playing, so its now-playing list is right. Not a
  /// play: `submission: false` is explicitly the "started" notification.
  void _announceNowPlaying() {
    final song = state.currentSong;
    if (song == null || song.id == _scrobbleAnnouncedId) return;
    if (!_ref.read(scrobbleEnabledProvider)) return;
    _scrobbleAnnouncedId = song.id;
    _scrobble(song.id, submission: false);
  }

  /// Records the play once the track has run far enough to count.
  ///
  /// Reads the position rather than timing the playback, which means seeking
  /// past the threshold counts the track. That is the same bargain every other
  /// Subsonic client makes, and the alternative — accumulating played time —
  /// buys accuracy in a case nobody hits by accident.
  void _maybeSubmitScrobble(Duration position) {
    final song = state.currentSong;
    if (song == null || song.id == _scrobbleSubmittedId) return;
    if (!_ref.read(scrobbleEnabledProvider)) return;

    // mpv reports the real duration a moment after the stream opens; until it
    // does, the length the server gave us for the track is the better number.
    final length = state.duration > Duration.zero
        ? state.duration
        : Duration(seconds: song.duration);

    final threshold = scrobbleThreshold(length);
    if (threshold == null || position < threshold) return;

    _scrobbleSubmittedId = song.id;
    _scrobble(song.id, submission: true, listenedAt: DateTime.now());
  }

  Future<void> _scrobble(
    String id, {
    required bool submission,
    DateTime? listenedAt,
  }) async {
    final client = _ref.read(subsonicClientProvider);
    final at = listenedAt ?? DateTime.now();

    // Offline, the server is not tried at all: a now-playing notice is
    // dropped and a completed play goes straight to the local queue below.
    final offline = _ref.read(isOfflineModeProvider);
    bool succeeded = false;
    if (client != null && !offline) {
      try {
        await client
            .scrobble(id, submission: submission, time: submission ? at : null)
            .timeout(const Duration(seconds: 5));
        succeeded = true;
        if (submission) {
          // Piggyback: Successful online scrobble triggers drain of any queued backlog
          _ref.read(scrobbleSyncServiceProvider).drainPendingScrobbles();
        }
      } catch (e) {
        AppLogger.w('Player', 'scrobble (submission: $submission) failed: $e');
      }
    }

    // When a completed play submission fails (or client is null/offline),
    // persist locally in Drift SQLite to sync once connection is restored.
    if (!succeeded && submission) {
      try {
        await _ref
            .read(scrobbleSyncServiceProvider)
            .enqueuePendingScrobble(id, at);
      } catch (e) {
        AppLogger.e('Player', 'Failed to persist offline scrobble: $e');
      }
    }
  }

  // ── EQ ────────────────────────────────────────────────────────────

  void _initEqListener() {
    _eqSub = _ref.listen<EqState>(eqProvider, (_, _) {
      _applyEq();
    });
    _autoEqSub = _ref.listen<AutoEqState>(autoEqProvider, (_, _) {
      _applyEq();
    });
    // Switching engine has to rebuild the chain immediately: the point of the
    // control is hearing the difference on the track already playing.
    _eqEngineSub = _ref.listen<EqEngine>(eqEngineProvider, (_, _) {
      _applyEq();
    });
    // Apply initial state
    _applyEq();
    // Starts following the output device, which swaps in each device's own
    // EQ profile (#69). It changes the providers above; the listeners apply.
    _ref.read(deviceEqControllerProvider);
  }

  /// Per-band gain in dB for the manual curve plus any AutoEQ correction.
  List<double> _combinedEqGains() {
    final eq = _ref.read(eqProvider);
    final autoEq = _ref.read(autoEqProvider);
    final gainsDb = List<double>.filled(eqBandCount, 0);

    if (eq.enabled) {
      for (var i = 0; i < eq.bands.length && i < eqBandCount; i++) {
        gainsDb[i] += eq.bands[i].gain;
      }
    }

    // AutoEQ correction sums on top of the manual curve.
    final profile = autoEq.activeProfile;
    if (profile != null && profile.points.isNotEmpty) {
      for (var i = 0; i < eqBandCount; i++) {
        gainsDb[i] += _interpolateGain(profile.points, eqBandFrequencies[i]);
      }
    }
    return gainsDb;
  }

  /// The EQ's share of the output gain: manual preamp, less headroom.
  ///
  /// The equalizer amplifies for real, and AutoEQ curves routinely carry bass
  /// shelves of +6 dB or more, so a boosted band on already-loud material clips
  /// audibly. Pull the whole chain down by the largest boost in the combined
  /// curve, which costs loudness but is the only way a positive band can be
  /// honoured cleanly.
  double _eqGainDb(List<double> gainsDb) {
    final eq = _ref.read(eqProvider);
    final maxBoostDb = gainsDb.fold<double>(0, (m, g) => g > m ? g : m);
    return (eq.enabled ? eq.preamp : 0.0) - maxBoostDb;
  }

  /// Serializes EQ applies so the last *request* wins, not the last completion.
  ///
  /// On startup the EQ read as on, with the right preset and engine, and was
  /// audibly not applied (#35). Three applies race at launch — the initial one,
  /// then one each as the stored EQ settings and AutoEQ profile finish loading
  /// from SharedPreferences — and each awaits mpv part-way through. The earliest
  /// ran before the stored settings had loaded, so it carried the default
  /// "EQ off", and it reached mpv last:
  ///
  ///     #1 ENTER enabled=false        (defaults, prefs not loaded yet)
  ///     #2 ENTER enabled=true  -> WRITE active=true
  ///     #3 ENTER enabled=true  -> WRITE active=true  DONE
  ///     #1                        WRITE active=false DONE   <- wins
  ///
  /// mpv keeps whatever landed last, so the filter was off while every provider
  /// the screen reads said it was on. Toggling fixed it because that apply ran
  /// with nothing to race.
  final _eqApply = CoalescingRunner();

  Future<void> _applyEq() => _eqApply.run(_applyEqOnce);

  Future<void> _applyEqOnce() async {
    try {
      await _applyVolumeGain();
      // Read after the await, not before it, so the curve written to mpv is the
      // one that is current at the moment of writing.
      final gainsDb = _combinedEqGains();

      // The same curve, handed to one filter or the other. Both branches see
      // the identical gainsDb, so switching engines cannot change what the EQ
      // is asking for — only how it is realized, which is the whole point of
      // being able to switch.
      final engine = _ref.read(eqEngineProvider);
      final bool active;
      final mpv.AudioEffects effects;

      switch (engine) {
        case EqEngine.parametric:
          final params = anequalizerParams(gainsDb);
          active = params.isNotEmpty;
          effects = const mpv.AudioEffects().copyWith(
            anequalizer: mpv.AnequalizerSettings(
              enabled: active,
              params: params,
            ),
          );
        case EqEngine.graphic:
          final params = superequalizerParams(gainsDb);
          active = params.isNotEmpty;
          effects = const mpv.AudioEffects().copyWith(
            superequalizer: mpv.SuperequalizerSettings(
              enabled: active,
              params: params,
            ),
          );
      }

      AppLogger.d(
        'PlayerEQ',
        () =>
            'EQ apply: engine=${engine.name}, active=$active, '
            'eqGain=${_eqGainDb(gainsDb).toStringAsFixed(1)}dB, '
            'gainsDb=${gainsDb.map((g) => g.toStringAsFixed(1)).join(",")}',
      );

      // Rewriting the filter chain rebuilds it, which is audible while a track
      // plays. Settings load just after launch and re-announce values that have
      // not changed, so an identical curve is not written again.
      final signature = '${engine.name}|$active|${gainsDb.join(",")}';
      if (signature == _lastAppliedEq) return;
      _lastAppliedEq = signature;

      // A fresh AudioEffects each time, so the engine that is not selected is
      // left disabled rather than lingering in the chain alongside the one that
      // is — both applying the same curve would double it.
      _pausedEqRefresh.eqChanging(playing: state.isPlaying);
      await _player.setAudioEffects(effects);
      if (mounted) {
        _eqTrace.written(
          describeEqWrite(
            engine: engine,
            active: active,
            gainsDb: gainsDb,
            outputGainDb: _lastAppliedGainDb ?? 0,
            playing: state.isPlaying,
          ),
        );
      }
    } catch (e, st) {
      AppLogger.e('PlayerEQ', 'EQ apply FAILED: $e', error: e, stackTrace: st);
    }
  }

  // ── Output gain, and ReplayGain ────────────────────────────────────
  //
  // mpv has exactly one volume-gain, and the last writer wins. The EQ owned it
  // outright until ReplayGain needed a say, and a second `setVolumeGain` caller
  // would not have layered on top — it would have silently thrown away the EQ's
  // headroom and put a boosted curve straight into clipping. Everything that
  // wants to move the output level goes through this one function.

  /// Applies the EQ's preamp and headroom, the ReplayGain offset for the
  /// playing track, and any fade currently in progress.
  Future<void> _applyVolumeGain() async {
    final total =
        _eqGainDb(_combinedEqGains()) + (_replayGainDb() ?? 0) + _fadeDb();
    _lastAppliedFadeDb = _fadeDb();
    // Nothing to say when nothing moved. This is called on every track change
    // for ReplayGain's sake, and mpv's own log showed the write landing inside
    // the gapless handover — writing a value it already holds is one more thing
    // touching the audio chain at the worst possible moment.
    if (_lastAppliedGainDb != null &&
        (total - _lastAppliedGainDb!).abs() < 0.01) {
      return;
    }
    _lastAppliedGainDb = total;
    await _player.setVolumeGain(total);
  }

  double _fadeDb() => fadeOffsetDb(
    position: state.position,
    duration: state.duration,
    fadeSeconds: _ref.read(playbackSettingsProvider).fadeSeconds,
  );

  /// Rides the output gain while a fade is in progress.
  ///
  /// Called on every position tick, so it re-applies only once the ramp has
  /// actually moved — a property set per frame for a value that has not changed
  /// is pure noise on the mpv side.
  void _updateFadeGain() {
    if (!_ref.read(playbackSettingsProvider).fading) return;
    if ((_fadeDb() - _lastAppliedFadeDb).abs() < 0.5) return;
    _applyVolumeGain();
  }

  /// The ReplayGain offset from the server's tags for the playing track, or
  /// null when the server gave none and mpv's own tag reading is in charge.
  double? _replayGainDb() {
    final song = state.currentSong;
    if (song == null) return null;
    return serverReplayGainDb(
      mode: _ref.read(playbackSettingsProvider).replayGain,
      trackGain: song.replayGainTrackGain,
      trackPeak: song.replayGainTrackPeak,
      albumGain: song.replayGainAlbumGain,
      albumPeak: song.replayGainAlbumPeak,
    );
  }

  // ── Transitions between tracks ─────────────────────────────────────

  void _initPlaybackSettings() {
    _playbackSub = _ref.listen<PlaybackSettings>(
      playbackSettingsProvider,
      (_, next) => _applyPlaybackSettings(next),
    );
    _applyPlaybackSettings(_ref.read(playbackSettingsProvider));
  }

  /// Pushes the transition settings at mpv.
  ///
  /// Prefetch is what actually buys gapless: it opens the next playlist entry
  /// while the current one is still playing, so the boundary is a decoder
  /// handover rather than a network round trip. It is only useful because the
  /// whole queue lives in mpv's playlist — see [_openQueue].
  Future<void> _applyPlaybackSettings(PlaybackSettings settings) async {
    // Unchanged settings re-announced as preferences load are not re-applied;
    // see [_lastAppliedEq] for why rewriting mpv mid-track matters.
    final signature = jsonEncode(settings.toJson());
    if (signature == _lastAppliedPlayback) return;
    _lastAppliedPlayback = signature;
    try {
      await _player.setGapless(
        // `weak` rather than `yes`: strict gapless demands identical format,
        // sample rate and channel count across the boundary, and a library of
        // mixed FLAC and Opus does not have that. `weak` keeps the output open
        // when it can and tolerates the switch when it cannot, which is what a
        // mixed queue needs.
        settings.gaplessActive ? mpv.Gapless.weak : mpv.Gapless.no,
      );
      await _player.setPrefetchPlaylist(settings.gaplessActive);

      // mpv's own ReplayGain is the fallback path, used only for tracks the
      // server had no tags for. Where the server did supply them they are
      // already in the volume-gain above, and leaving this set as well would
      // apply the correction twice.
      await _player.setReplayGain(
        mpv.ReplayGainSettings(
          mode: switch (settings.replayGain) {
            ReplayGainMode.off => mpv.ReplayGain.no,
            ReplayGainMode.track => mpv.ReplayGain.track,
            ReplayGainMode.album => mpv.ReplayGain.album,
          },
          // Let mpv hold the level down rather than allowing it to clip; the
          // server-tag path does the same thing with the peak value.
          clip: false,
        ),
      );
      await _applyVolumeGain();
    } catch (e) {
      AppLogger.w('Player', 'Playback settings apply failed: $e');
    }
  }

  void _initAudioOutputSettings() {
    _audioOutputSub = _ref.listen<AudioOutputSettings>(
      audioOutputSettingsProvider,
      (_, next) => _applyAudioOutputSettings(next),
    );
    _applyAudioOutputSettings(_ref.read(audioOutputSettingsProvider));
  }

  Future<void> _applyAudioOutputSettings(AudioOutputSettings settings) async {
    // Device, sample rate, format and exclusive mode each reopen the audio
    // output — a gap in whatever is playing — so an unchanged set is skipped.
    final signature = jsonEncode(settings.toJson());
    if (signature == _lastAppliedOutput) return;
    _lastAppliedOutput = signature;
    try {
      if (Platform.isLinux) {
        if (settings.engine.aoValue.isNotEmpty) {
          await _player.setRawProperty('ao', settings.engine.aoValue);
        }
        await _player.setAudioMediaRole(true);
      }

      // Output device
      if (settings.deviceName == 'auto') {
        await _player.setAudioDevice(
          const mpv.Device(name: 'auto', description: 'System Default'),
        );
      } else {
        await _player.setAudioDevice(
          mpv.Device(
            name: settings.deviceName,
            description: settings.deviceDescription,
          ),
        );
      }

      // Exclusive mode
      await _player.setAudioExclusive(settings.exclusive);

      // Sample rate: mpv accepts integer Hz or '0' for auto/source rate
      final rateVal = switch (settings.sampleRate) {
        '44.1 kHz' => '44100',
        '48 kHz' => '48000',
        '88.2 kHz' => '88200',
        '96 kHz' => '96000',
        '192 kHz' => '192000',
        _ => '0',
      };
      await _player.setRawProperty('audio-samplerate', rateVal);

      // Bit depth / format: mpv accepts format strings ('s16', 's24', 'float')
      final formatVal = switch (settings.bitDepth) {
        '16-bit' => 's16',
        '24-bit' => 's24',
        '32-bit float' => 'float',
        _ => '',
      };
      if (formatVal.isNotEmpty) {
        await _player.setRawProperty('audio-format', formatVal);
      }
    } catch (e) {
      AppLogger.w('Player', 'Audio output settings apply failed: $e');
    }
  }

  /// Sample an AutoEQ GraphicEQ curve at [freq], interpolating in log-frequency
  /// space between the two surrounding points.
  static double _interpolateGain(List<GraphicEqPoint> pts, double freq) {
    if (pts.isEmpty) return 0;
    if (freq <= pts.first.frequency) return pts.first.gain;
    if (freq >= pts.last.frequency) return pts.last.gain;

    for (var i = 0; i < pts.length - 1; i++) {
      final a = pts[i];
      final b = pts[i + 1];
      if (freq >= a.frequency && freq <= b.frequency) {
        final span = math.log(b.frequency) - math.log(a.frequency);
        if (span <= 0) return a.gain;
        final t = (math.log(freq) - math.log(a.frequency)) / span;
        return a.gain + (b.gain - a.gain) * t;
      }
    }
    return pts.last.gain;
  }

  // ── Rating and favorites for the playing track ────────────────────
  //
  // Applied optimistically and reverted if the server rejects it. The player
  // holds the only copy of the current song that the mini player and
  // now-playing screen read, so the local update has to happen here rather
  // than by invalidating some album provider — the track in the queue is what
  // is on screen.

  /// Sets the star rating (0-5) of the playing track.
  ///
  /// The queue is still this notifier's own list of [Song] objects rather than a
  /// view of the database, so the local copy is patched here as well. Once the
  /// queue reads from the database that second step goes away; until then a
  /// repository write alone would update every other screen and not this one.
  Future<void> rateCurrentSong(int rating) async {
    final song = state.currentSong;
    final repo = _ref.read(libraryRepositoryProvider);
    if (song == null || repo == null) return;

    _replaceSongInQueue(song.copyWith(userRating: rating));
    try {
      await repo.setRating(EntityRef(EntityType.song, song.id), rating: rating);
    } catch (e) {
      AppLogger.w('Player', 'setRating failed: $e');
      _replaceSongInQueue(song);
    }
  }

  /// Toggles the favorite (starred) flag of the playing track.
  Future<void> toggleCurrentSongStarred() async {
    final song = state.currentSong;
    final repo = _ref.read(libraryRepositoryProvider);
    if (song == null || repo == null) return;

    final next = !song.starred;
    _replaceSongInQueue(song.copyWith(starred: next));
    try {
      await repo.setFavorite(
        EntityRef(EntityType.song, song.id),
        favorite: next,
      );
    } catch (e) {
      AppLogger.w('Player', 'star/unstar failed: $e');
      _replaceSongInQueue(song);
    }
  }

  /// Swaps the song at the current queue position, keeping queue and
  /// currentSong consistent — they are separate fields and a mismatch shows up
  /// as the UI disagreeing with itself.
  void _replaceSongInQueue(Song song) {
    final queue = [...state.queue];
    final i = state.queueIndex;
    if (i >= 0 && i < queue.length) queue[i] = song;
    state = state.copyWith(currentSong: song, queue: queue);
    _debounceSaveQueue();
  }

  // ── Queue manipulation ─────────────────────────────────────────────

  /// Inserts [songs] directly after the playing track, leaving the rest of the
  /// queue in order — the "play next" of the album header, as distinct from
  /// [addToQueue], which appends to the end.
  void playNext(List<Song> songs) {
    if (songs.isEmpty) return;
    if (state.queue.isEmpty) {
      replaceQueue(songs);
      return;
    }
    final queue = [...state.queue];
    final at = (state.queueIndex + 1).clamp(0, queue.length);
    queue.insertAll(at, songs);
    state = state.copyWith(queue: queue);
    _insertIntoMpvQueue(songs, at);
    _debounceSaveQueue();
  }

  void addToQueue(List<Song> songs) {
    if (songs.isEmpty) return;
    final newQueue = [...state.queue, ...songs];
    state = state.copyWith(queue: newQueue);
    _insertIntoMpvQueue(songs, state.queue.length - songs.length);
    _debounceSaveQueue();
  }

  /// Mirrors a queue insertion into mpv's playlist.
  ///
  /// Appended and then moved into place rather than reloaded: mpv has no
  /// insert, and reloading the playlist to add one track would restart whatever
  /// is playing. Anything that goes wrong here only costs the mirror, which
  /// [_playIndex] rebuilds on the next skip.
  Future<void> _insertIntoMpvQueue(List<Song> songs, int at) =>
      _editPlaylist(() async {
        var map = _mpvMap.shiftedForInsert(at, songs.length);
        if (!map.matches(state.queue)) {
          // Already out of step with mpv; leave it to be rebuilt wholesale.
          _mpvMap = MpvQueueMap.empty;
          return;
        }
        try {
          final transcode = state.activeTranscode;
          for (var i = 0; i < songs.length; i++) {
            final queueIndex = at + i;
            final ({Uri uri, String? file}) source;
            try {
              source = _sourceOf(songs[i], transcode);
            } catch (_) {
              // Not playable right now (not downloaded, offline): left out of
              // mpv, like the gaps _openQueue leaves.
              continue;
            }
            await _player.add(mpv.Media(source.uri.toString()));
            final from = map.length;
            final to = map.slotFor(queueIndex);
            map = map.withEntry(queueIndex, songs[i].id, source.file);
            if (from != to) await _player.move(from, to);
          }
          _mpvMap = map;
        } catch (e) {
          AppLogger.w('Player', 'Queue insert into mpv failed: $e');
          _mpvMap = MpvQueueMap.empty;
        }
      });

  /// The edit of mpv's playlist under way, if any. See [_editPlaylist].
  Future<void>? _playlistEdit;

  /// Runs [edit] once no other edit of mpv's playlist is under way.
  ///
  /// Loading, inserting and swapping in downloads each take several mpv
  /// commands and work out slots from the playlist as it stood when they
  /// began. Interleaved, one moves entries the other is counting, and mpv
  /// ends up playing a different song from the one shown. With nothing under
  /// way, [edit] starts straight away, as if called directly.
  Future<T> _editPlaylist<T>(Future<T> Function() edit) async {
    while (_playlistEdit != null) {
      await _playlistEdit;
    }
    final done = Completer<void>();
    _playlistEdit = done.future;
    try {
      return await edit();
    } finally {
      _playlistEdit = null;
      done.complete();
    }
  }

  /// How close to the end of a track the entry after it is left alone, since
  /// a gapless advance onto it is imminent. See [_playDownloadsFromDisk].
  static const _swapCutoff = Duration(seconds: 10);

  /// Points mpv at the downloads of queued songs it was handed as streams.
  ///
  /// mpv keeps what it was given when the queue loaded, so an album downloaded
  /// while queued went on streaming — transcoded, over cellular — with the
  /// files already on disk. Only entries after the playing one are swapped:
  /// swapping the playing entry restarts the track, and swapping an earlier
  /// one moves mpv's index under it. [_playIndex] reloads for those instead.
  ///
  /// The entry right after the playing one is skipped in the last
  /// [_swapCutoff] of a track. mpv swaps an entry by removing it and inserting
  /// the file; a gapless advance onto it in between would skip the song.
  Future<void> _playDownloadsFromDisk(Set<String> downloaded) =>
      _editPlaylist(() async {
        for (final queueIndex in _mpvMap.streamedAfter(state.queueIndex)) {
          if (!mounted || !_mpvQueueInSync) return;
          final song = state.queue[queueIndex];
          if (!downloaded.contains(song.id)) continue;
          final slot = _mpvMap.mpvIndexOf(queueIndex);
          if (slot == null || slot <= _player.state.playlist.index) continue;
          if (slot == _player.state.playlist.index + 1 &&
              state.duration - state.position < _swapCutoff) {
            continue;
          }
          final file = _findCachedSongPath(song);
          if (file == null) continue;
          try {
            await _player.replace(slot, mpv.Media(Uri.file(file).toString()));
          } catch (e) {
            AppLogger.w('Player', 'Swapping in a download failed: $e');
            return;
          }
          _mpvMap = _mpvMap.withFile(queueIndex, file);
          PlaybackTrace.record(
            'track ${queueIndex + 1} now plays from its download',
          );
        }
      });

  /// Swaps queued streams for their downloads as downloads finish.
  void _initDownloadListener() {
    _downloadsSub = _ref.listen<AsyncValue<Set<String>>>(
      downloadedSongIdsProvider,
      (previous, next) {
        final added = (next.valueOrNull ?? const <String>{}).difference(
          previous?.valueOrNull ?? const <String>{},
        );
        if (added.isEmpty) return;
        // Deferred: a listener that reads providers mid-refresh throws
        // "Concurrent modification during iteration".
        scheduleMicrotask(() {
          if (!mounted) return;
          _playDownloadsFromDisk(added).catchError((Object e) {
            AppLogger.w('Player', 'Swapping in downloads failed: $e');
          });
        });
      },
    );
  }

  Future<void> playTracks(List<Song> songs, {int initialIndex = 0}) async {
    if (songs.isEmpty) return;
    notePlayRequested();
    _resetScrobble();
    final idx = initialIndex.clamp(0, songs.length - 1);
    state = state.copyWith(
      queue: songs,
      queueIndex: idx,
      currentSong: songs[idx],
      isPlaying: true,
    );
    await _openQueue(songs, idx, play: true);
    _updateNowPlayingForSong(songs[idx], isPlaying: true);
    _applyVolumeGain();
    _debounceSaveQueue();
    _audioHandler?.updateFromPlayerState(state);
  }

  Future<void> replaceQueue(List<Song> songs) async {
    await playTracks(songs, initialIndex: 0);
  }

  // ── Play queue persistence ──────────────────────────────────────────

  static const _prefsKeyQueue = 'flax_play_queue';
  static const _prefsKeyCurrentId = 'flax_play_queue_current';
  static const _prefsKeyPositionMs = 'flax_play_queue_position';

  /// When the queue was last saved on this device, in ms since the epoch.
  static const _prefsKeySavedAt = 'flax_play_queue_saved_at';

  /// The [_prefsKeySavedAt] of the last save the server accepted. Equal to it
  /// when the server has this device's latest queue.
  static const _prefsKeyServerSavedAt = 'flax_play_queue_server_saved_at';
  static const _prefsKeyVolume = 'flax_volume';
  static const _prefsKeyMuted = 'flax_muted';

  /// The queue this device had saved when it launched, for weighing against
  /// the server's. See [chooseRestoredQueue].
  SavedQueue? _savedAtLaunch;

  /// Whether the last save reached the server, so the trace notes only when
  /// that changes rather than every ten seconds.
  bool? _lastServerSaveOk;

  Future<void> _restorePlayQueue() async {
    // This device's queue first: it is on disk, so Now Playing, the media
    // session and Android Auto have something to show at once.
    final restoredLocally = await _restoreFromLocal();
    final syncQueue = await _ref
        .read(syncQueueWithServerProvider.notifier)
        .loaded;
    if (syncQueue) {
      // Then the server's, which may be newer. Awaited, so a resume from the
      // car or a media button waits for it too, within [waitForRestore]'s
      // limit; it used to run on its own, and a play that arrived first always
      // kept this device's queue while one started from the app did not.
      await _restoreFromServer();
    } else if (!restoredLocally) {
      AppLogger.i('Player', 'No play queue to restore');
    }
  }

  Future<bool> _restoreFromServer() async {
    if (_ref.read(isOfflineModeProvider)) {
      PlaybackTrace.record(
        'offline: not checking the server for a newer queue',
      );
      return false;
    }
    final queueBefore = state.queue;
    final requestsBefore = _playRequests;
    bool playRequested() => _playRequests != requestsBefore;
    try {
      final client = _ref.read(subsonicClientProvider);
      if (client == null) return false;

      final pq = await client.getPlayQueue();
      if (pq == null || pq.songs.isEmpty) {
        PlaybackTrace.record('the server has no saved queue');
        if (_savedAtLaunch?.reachedServer == false) unawaited(_saveQueue());
        return false;
      }
      PlaybackTrace.record('server queue: ${_describeServerQueue(pq)}');

      // The server queue only fills in for the local one; it never replaces a
      // queue that has been touched since, and never interrupts playback. It
      // used to, which reloaded mpv under a track that had just started.
      if (!identical(state.queue, queueBefore) ||
          state.isPlaying ||
          playRequested()) {
        PlaybackTrace.record(
          'server queue arrived after playback or a queue change; kept ours',
        );
        return false;
      }

      final decision = chooseRestoredQueue(local: _savedAtLaunch, server: pq);
      if (!decision.takeServer) {
        PlaybackTrace.record('kept this device\'s queue: ${decision.reason}');
        if (decision.pushLocal) {
          PlaybackTrace.record('sending this device\'s queue to the server');
          unawaited(_saveQueue());
        }
        return true;
      }

      PlaybackTrace.record('took the server\'s queue: ${decision.reason}');
      await _applyRestoredQueue(
        pq.songs,
        pq.currentIndex,
        pq.positionMs,
        standDown: playRequested,
      );
      // Saved here too, so an offline launch next time resumes it. It came
      // from the server, so the server already has it.
      final savedAt = pq.changed ?? DateTime.now();
      _saveLocal(
        pq.songs,
        pq.songs[pq.currentIndex].id,
        pq.positionMs,
        savedAt,
        reachedServer: true,
      );
      AppLogger.i(
        'Player',
        'Restored from server: ${pq.songs.length} songs, '
            'index=${pq.currentIndex}, position=${pq.positionMs}ms',
      );
      return true;
    } catch (e) {
      PlaybackTrace.record('could not check the server\'s queue: $e');
      return false;
    }
  }

  static String _describeServerQueue(PlayQueue pq) {
    final place = describeQueuePlace(pq.songs, pq.currentIndex, pq.positionMs);
    final changed = pq.changed;
    final when = changed == null ? '' : ', saved ${_traceTime(changed)}';
    final by = pq.changedBy == null ? '' : ' by ${pq.changedBy}';
    return '$place$when$by';
  }

  /// Local date and time to the second, as the trace writes them.
  static String _traceTime(DateTime t) =>
      t.toLocal().toIso8601String().substring(0, 19);

  Future<bool> _restoreFromLocal() async {
    final queueBefore = state.queue;
    try {
      final prefs = await SharedPreferences.getInstance();
      final queueJson = prefs.getString(_prefsKeyQueue);
      if (queueJson == null) {
        PlaybackTrace.record('no queue saved on this device');
        return false;
      }

      final List<dynamic> decoded = jsonDecode(queueJson) as List<dynamic>;
      final songs = decoded
          .map((e) => Song.fromJson(e as Map<String, dynamic>))
          .toList();
      if (songs.isEmpty) return false;

      final currentId = prefs.getString(_prefsKeyCurrentId);
      final positionMs = prefs.getInt(_prefsKeyPositionMs) ?? 0;
      final savedAtMs = prefs.getInt(_prefsKeySavedAt);
      final savedAt = savedAtMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(savedAtMs);
      // A queue saved before flax kept these is treated as on the server,
      // which is what every launch assumed until then.
      final reachedServer =
          savedAtMs == null ||
          savedAtMs == prefs.getInt(_prefsKeyServerSavedAt);
      _savedAtLaunch = SavedQueue(
        songIds: [for (final s in songs) s.id],
        currentId: currentId,
        positionMs: positionMs,
        savedAt: savedAt,
        reachedServer: reachedServer,
      );

      int idx = 0;
      if (currentId != null) {
        final found = songs.indexWhere((s) => s.id == currentId);
        if (found >= 0) idx = found;
      }

      PlaybackTrace.record(
        'this device\'s queue: ${describeQueuePlace(songs, idx, positionMs)}'
        '${savedAt == null ? '' : ', saved ${_traceTime(savedAt)}'}'
        '${reachedServer ? '' : ', never reached the server'}',
      );
      if (!identical(state.queue, queueBefore)) {
        PlaybackTrace.record('a queue was chosen before it loaded; kept that');
        return false;
      }
      await _applyRestoredQueue(songs, idx, positionMs);
      return true;
    } catch (e) {
      PlaybackTrace.record('could not read this device\'s queue: $e');
      return false;
    }
  }

  Future<void> _applyRestoredQueue(
    List<Song> songs,
    int idx,
    int positionMs, {
    bool Function()? standDown,
  }) async {
    final song = songs[idx];
    final position = Duration(milliseconds: positionMs);

    state = state.copyWith(
      queue: songs,
      queueIndex: idx,
      currentSong: song,
      position: position,
      duration: Duration(seconds: song.duration),
    );

    // Open the queue paused at the saved position if the track is cached locally,
    // or if the server is verified reachable. If the track is not cached and the app
    // is offline or server unreachable, do NOT pass remote stream URLs to mpv on launch.
    final isCached = _isSongCached(song);
    final isOffline = _ref.read(isOfflineModeProvider);
    final reachability = _ref.read(serverReachabilityProvider);

    if (isCached || (!isOffline && reachability.isReachable)) {
      try {
        await _openAt(songs, idx, position, play: false, standDown: standDown);
      } catch (e) {
        // Offline — can't open stream, but state is set so UI shows the queue
        AppLogger.w('Player', 'Could not open stream (offline?): $e');
      }
    } else {
      AppLogger.i(
        'Player',
        'Restored track "${song.title}" is not cached and app is offline/unreachable. Skipping remote stream pre-load.',
      );
    }

    _lastSavedPositionSec = position.inSeconds;
    _lastNowPlayingSongId = null;
    _updateNowPlayingForSong(song, isPlaying: false, position: position);
  }

  void _debounceSaveQueue() {
    _saveQueueTimer?.cancel();
    _saveQueueTimer = Timer(const Duration(seconds: 2), _saveQueue);
  }

  Future<void> _saveQueue() async {
    final song = state.currentSong;
    final queue = state.queue;
    final positionMs = state.position.inMilliseconds;
    if (song == null || queue.isEmpty) return;
    final savedAt = DateTime.now();

    // Always save locally
    final local = _saveLocal(queue, song.id, positionMs, savedAt);

    // Only save to server if server queue sync is enabled, and never while
    // offline — the local copy above is what the next launch restores.
    // Providers are read before waiting on the setting, since this also runs
    // as the player is disposed.
    final syncQueue = _ref.read(syncQueueWithServerProvider.notifier).loaded;
    if (_ref.read(isOfflineModeProvider)) {
      _noteServerSave(false, 'offline');
      return;
    }

    try {
      final client = _ref.read(subsonicClientProvider);
      if (client == null || !await syncQueue) return;

      await client.savePlayQueue(
        queue.map((s) => s.id).toList(),
        song.id,
        positionMs,
      );
      await local;
      await _markReachedServer(savedAt);
      _noteServerSave(true);
    } catch (e) {
      AppLogger.w('Player', 'Failed to save play queue to server: $e');
      _noteServerSave(false, '$e');
    }
  }

  /// Traces a change in whether queue saves reach the server.
  void _noteServerSave(bool ok, [String? why]) {
    if (_lastServerSaveOk == ok) return;
    _lastServerSaveOk = ok;
    PlaybackTrace.record(
      ok
          ? 'queue saves reach the server'
          : 'queue saved on this device only ($why)',
    );
  }

  Future<void> _saveLocal(
    List<Song> songs,
    String currentId,
    int positionMs,
    DateTime savedAt, {
    bool reachedServer = false,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final songsJson = jsonEncode(songs.map((s) => s.toJson()).toList());
      await prefs.setString(_prefsKeyQueue, songsJson);
      await prefs.setString(_prefsKeyCurrentId, currentId);
      await prefs.setInt(_prefsKeyPositionMs, positionMs);
      await prefs.setInt(_prefsKeySavedAt, savedAt.millisecondsSinceEpoch);
      if (reachedServer) await _markReachedServer(savedAt);
    } catch (e) {
      AppLogger.w('Player', 'Failed to save play queue locally: $e');
    }
  }

  /// Records that the save made at [savedAt] reached the server. A later save
  /// made meanwhile keeps its own time, so it still reads as not sent.
  Future<void> _markReachedServer(DateTime savedAt) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(
        _prefsKeyServerSavedAt,
        savedAt.millisecondsSinceEpoch,
      );
    } catch (e) {
      AppLogger.w('Player', 'Failed to note the queue reached the server: $e');
    }
  }

  /// Plays the queue. [source] says what asked, for the playback trace.
  ///
  /// A play or pause from anywhere but audio focus is a choice, and cancels
  /// resuming when an interruption ends.
  Future<void> play({String source = 'app'}) {
    _audioFocus.cancel();
    notePlayRequested();
    return _play(source);
  }

  Future<void> _play(String source) async {
    PlaybackTrace.record('play ($source)');
    _intent.play();
    await waitForRestore();
    if (mounted) {
      state = state.copyWith(clearPlaybackError: true);
    }
    if (state.queue.isNotEmpty && !state.isPlaying) {
      PlaybackTrace.record(
        'resuming ${describeQueuePlace(state.queue, state.queueIndex, state.position.inMilliseconds)}',
      );
    }
    if (state.queue.isNotEmpty && !_mpvQueueInSync) {
      await _openAt(state.queue, state.queueIndex, state.position, play: true);
    } else {
      await _startPlayback();
    }
  }

  /// Pauses. [source] says what asked, for the playback trace.
  Future<void> pause({String source = 'app'}) {
    _audioFocus.cancel();
    return _pause(source);
  }

  Future<void> _pause(String source) async {
    PlaybackTrace.record('pause ($source)');
    _intent.pause();
    await _player.pause();
    _saveQueue();
  }

  Future<void> togglePlayPause() async {
    if (state.isPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  Future<void> next() async {
    if (state.queue.isEmpty) return;
    var nextIndex = state.queueIndex + 1;
    if (nextIndex >= state.queue.length) {
      if (state.repeatMode == RepeatMode.all) {
        nextIndex = 0;
      } else {
        return;
      }
    }
    await _playIndex(nextIndex);
  }

  Future<void> previous() async {
    if (state.queue.isEmpty) return;
    if (state.position.inSeconds > 3) {
      await seek(Duration.zero);
      return;
    }
    var prevIndex = state.queueIndex - 1;
    if (prevIndex < 0) {
      if (state.repeatMode == RepeatMode.all) {
        prevIndex = state.queue.length - 1;
      } else {
        await seek(Duration.zero);
        return;
      }
    }
    await _playIndex(prevIndex);
  }

  Future<void> seek(Duration position) async {
    await _player.seek(position);
  }

  // ── Volume ────────────────────────────────────────────────────────────
  //
  // mpv does not treat its `volume` property as a linear amplitude. From
  // mpv's audio_get_gain():
  //
  //     float gain = MPMAX(opts->softvol_volume / 100.0, 0);
  //     gain = pow(gain, 3);
  //     gain *= db_gain(opts->softvol_gain);
  //
  // so the property is *already* cubed on the way to the output. Passing the
  // fader position straight through (the old `setVolume(pos * 100)`) therefore
  // produced gain = pos^3: -18 dB at half travel and -36 dB at a quarter. Every
  // usable listening level was squeezed into the top of the fader and the
  // bottom half was effectively mute, which is what made small adjustments feel
  // by turns useless and drastic.
  //
  // Instead we impose our own taper. A fader that is *linear in dB* is
  // tempting — equal travel would give equal perceived change — but over any
  // range wide enough to reach a late-night level it puts mid-travel absurdly
  // low (-30 dB for a 60 dB range), and stacked on a low OS volume plus an
  // AutoEQ preamp of -6..-12 dB, half the fader is inaudible. Tried it; it
  // reads as "the volume cuts out halfway".
  //
  // So: a square-law taper, amplitude = pos^2, the conventional audio fader
  // curve. Half travel lands at -12 dB (a real, usable level), it still reaches
  // deep attenuation near the bottom, and it approaches silence continuously
  // rather than needing an artificial floor. Solving
  //
  //     (v/100)^3 = pos^kFaderAmplitudeExponent
  //
  // for v gives v = 100 * pos^(exponent/3).
  //
  //     pos 1.00 ->   0.0 dB      pos 0.30 -> -20.9 dB
  //     pos 0.75 ->  -2.5 dB      pos 0.20 -> -28.0 dB
  //     pos 0.50 -> -12.0 dB      pos 0.10 -> -40.0 dB
  //
  // Raise the exponent for a steeper fader, lower it for a flatter one; 2.0 is
  // the usual choice and 3.0 would reproduce mpv's own untreated curve.

  /// Exponent of the amplitude taper. 2.0 = square law.
  static const double kFaderAmplitudeExponent = 2.0;

  /// Fader position below which we snap to true silence, so that stepping down
  /// with the keyboard or scroll wheel can actually reach zero instead of
  /// chasing an asymptote. -60 dB under the square law.
  static const double _faderSilenceThreshold = 0.0316;

  /// Attenuation in dB for a fader position in (0, 1]. Returns null at zero,
  /// which is silence and has no finite dB value.
  static double faderToDb(double pos) {
    final clamped = pos.clamp(0.0, 1.0);
    return 20 * kFaderAmplitudeExponent * math.log(clamped) / math.ln10;
  }

  /// Inverse of [faderToDb]: the fader position that yields [db] attenuation.
  static double dbToFader(double db) =>
      math.pow(10, db / (20 * kFaderAmplitudeExponent)).toDouble();

  /// Fader position (0..1) to the value mpv's `volume` property wants (0..100),
  /// pre-compensated for mpv's internal cubing.
  static double faderToMpvVolume(double pos) {
    final clamped = pos.clamp(0.0, 1.0);
    if (clamped <= 0) return 0;
    return 100 * math.pow(clamped, kFaderAmplitudeExponent / 3.0).toDouble();
  }

  /// Sets the fader position. [volume] is a position in 0..1, not a gain.
  Future<void> setVolume(double volume) async {
    final clamped = volume.clamp(0.0, 1.0);
    // Moving the fader off zero is an unmute — matches every OS volume control.
    final unmute = state.muted && clamped > 0;
    state = state.copyWith(volume: clamped, muted: unmute ? false : null);
    if (unmute) await _player.setMute(false);
    await _player.setVolume(faderToMpvVolume(clamped));
    _saveVolume();
  }

  /// Nudges the fader by [deltaDb] decibels, for keyboard and scroll-wheel
  /// adjustment. Stepping in dB rather than in fader percent keeps every step
  /// the same perceived size, even though the fader itself is not dB-linear.
  Future<void> adjustVolumeDb(double deltaDb) async {
    if (state.volume <= 0 && deltaDb <= 0) return;
    // Stepping up from silence starts from the silence threshold rather than
    // from -infinity.
    final currentDb = state.volume <= 0
        ? faderToDb(_faderSilenceThreshold)
        : faderToDb(state.volume);
    final targetDb = math.min(currentDb + deltaDb, 0.0);
    final pos = dbToFader(targetDb);
    // Snap to true silence once stepping down passes the floor.
    await setVolume(pos <= _faderSilenceThreshold ? 0.0 : pos);
  }

  Future<void> toggleMute() async {
    final next = !state.muted;
    state = state.copyWith(muted: next);
    await _player.setMute(next);
    _saveVolume();
  }

  Future<void> _saveVolume() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_prefsKeyVolume, state.volume);
      await prefs.setBool(_prefsKeyMuted, state.muted);
    } catch (e) {
      AppLogger.w('Player', 'Failed to save volume: $e');
    }
  }

  /// Volume is restored on launch; without this every start was full-scale
  /// regardless of where the fader was left.
  Future<void> _restoreVolume() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final pos = prefs.getDouble(_prefsKeyVolume);
      final muted = prefs.getBool(_prefsKeyMuted) ?? false;
      final clamped = (pos ?? 1.0).clamp(0.0, 1.0);
      state = state.copyWith(volume: clamped, muted: muted);
      await _player.setVolume(faderToMpvVolume(clamped));
      if (muted) await _player.setMute(true);
    } catch (e) {
      AppLogger.w('Player', 'Failed to restore volume: $e');
    }
  }

  /// Toggles the shuffle flag.
  ///
  /// Deliberately does *not* call mpv's own shuffle any more. That call was
  /// harmless while mpv only ever held the one file it was playing, but mpv now
  /// holds the whole queue, and shuffling it server-side would reorder the
  /// playlist out from under [_mpvMap] — every index mpv reported after
  /// that would name the wrong song.
  ///
  /// Shuffle therefore still only sets a flag; ordering by it is unimplemented,
  /// exactly as it was before, and wants its own issue.
  Future<void> toggleShuffle() async {
    state = state.copyWith(shuffle: !state.shuffle);
  }

  void setRepeatMode(RepeatMode mode) {
    state = state.copyWith(repeatMode: mode);
    switch (mode) {
      case RepeatMode.one:
        _player.setLoop(mpv.Loop.file);
      case RepeatMode.off:
      case RepeatMode.all:
        _player.setLoop(mpv.Loop.off);
    }
  }

  void cycleRepeatMode() {
    final modes = RepeatMode.values;
    final nextMode = modes[(state.repeatMode.index + 1) % modes.length];
    setRepeatMode(nextMode);
  }

  Future<void> playTrackAt(int index) => _playIndex(index);

  @override
  void dispose() {
    _saveQueueTimer?.cancel();
    _saveQueue();
    for (final sub in _subs) {
      sub.cancel();
    }
    _subs.clear();
    _nowPlaying.onPlay = null;
    _nowPlaying.onPause = null;
    _nowPlaying.onTogglePlayPause = null;
    _nowPlaying.onNext = null;
    _nowPlaying.onPrevious = null;
    _nowPlaying.onSeek = null;
    _nowPlaying.clear();
    _eqSub?.close();
    _autoEqSub?.close();
    _eqEngineSub?.close();
    _eqTrace.flush();
    _playbackSub?.close();
    _audioOutputSub?.close();
    _downloadsSub?.close();
    _probe?.dispose();
    _player.dispose();
    super.dispose();
  }
}
