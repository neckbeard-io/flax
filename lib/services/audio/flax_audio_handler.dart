import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:collection/collection.dart';
import 'package:rxdart/rxdart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flax/core/logging/app_logger.dart';
import 'package:flax/core/logging/playback_trace.dart';
import 'package:flax/core/providers/library_provider.dart';
import 'package:flax/core/providers/connectivity_provider.dart';
import 'package:flax/core/providers/offline_mode_provider.dart';
import 'package:flax/core/providers/server_provider.dart';
import 'package:flax/domain/enums.dart';
import 'package:flax/domain/models/models.dart';
import 'package:flax/domain/repositories/library_repository.dart';
import 'package:flax/features/player/player_provider.dart';
import 'package:flax/features/settings/android_auto_settings.dart';
import 'package:flax/services/audio/media_session_art.dart';
import 'package:flax/services/platform/car_connection_service.dart';
import 'package:flax/services/subsonic/subsonic_client.dart';
import 'package:flax/shared/widgets/cover_art_cache.dart';
import 'package:flax/shared/widgets/cover_index.dart';

/// Android Auto & background media session handler for Flax.
///
/// Implements Android `MediaBrowserServiceCompat` to provide the vehicle
/// dashboard with a browse tree (up to four of Recently Added, Artists, Albums,
/// Playlists and Favorites, as chosen in [androidAutoTabsProvider]) and
/// integrates transport controls with [PlayerNotifier].
class FlaxAudioHandler extends BaseAudioHandler {
  final ProviderContainer _container;
  final bool _android;

  // Vector icon resources for Android Auto containers and fallbacks
  static final Uri _icMusicNote = Uri.parse(
    'android.resource://com.flaxplayer.flax/drawable/ic_music_note',
  );
  static final Uri _icFavoriteHeart = Uri.parse(
    'android.resource://com.flaxplayer.flax/drawable/ic_favorite_heart',
  );
  static final Uri _icStarRating = Uri.parse(
    'android.resource://com.flaxplayer.flax/drawable/ic_star_rating',
  );
  static final Uri _icAlbumCollection = Uri.parse(
    'android.resource://com.flaxplayer.flax/drawable/ic_album_collection',
  );
  static final Uri _icArtistAvatar = Uri.parse(
    'android.resource://com.flaxplayer.flax/drawable/ic_artist_avatar',
  );

  // The root's tab icons. Android Auto draws a tab's icon in a single color,
  // so these are white glyphs on nothing: the colored tiles above, drawn that
  // way, came out as solid squares.
  static final Uri _icTabRecentlyAdded = Uri.parse(
    'android.resource://com.flaxplayer.flax/drawable/ic_tab_recently_added',
  );
  static final Uri _icTabArtists = Uri.parse(
    'android.resource://com.flaxplayer.flax/drawable/ic_tab_artists',
  );
  static final Uri _icTabAlbums = Uri.parse(
    'android.resource://com.flaxplayer.flax/drawable/ic_tab_albums',
  );
  static final Uri _icTabPlaylists = Uri.parse(
    'android.resource://com.flaxplayer.flax/drawable/ic_tab_playlists',
  );
  static final Uri _icTabFavorites = Uri.parse(
    'android.resource://com.flaxplayer.flax/drawable/ic_tab_favorites',
  );

  bool get _isOffline {
    final isGlobalOffline = _container.read(isOfflineModeProvider);
    if (isGlobalOffline) return true;
    final autoOfflineSetting = _container.read(
      offlineOnAndroidAutoSettingProvider,
    );
    final isCar = _container.read(isCarConnectedProvider);
    if (autoOfflineSetting && isCar) return true;

    // In vehicle / Android Auto context, if server reachability is not confirmed reachable,
    // operate offline so browse tree queries and playback never stall or attempt to stream missing files.
    if (isCar) {
      final reachability = _container.read(serverReachabilityProvider);
      if (!reachability.isReachable) return true;
    }

    return false;
  }

  // Root category node identifiers for Android Auto
  static const String kRootId = 'flax_root';
  // Not 'recent': audio_service's resumption root already has that id, so
  // Android Auto asking what to resume was handed this tab's albums.
  static const String kRecentNode = 'recently_added';
  static const String kArtistsNode = 'artists';
  static const String kAlbumsNode = 'albums';
  static const String kPlaylistsNode = 'playlists';
  static const String kFavoritesNode = 'favorites';

  static const _playlistTrackPrefix = 'playlist-track/';

  /// The id of a row on a playlist's page in the browse tree.
  ///
  /// A song's own id would not do: tapping one queues its album, and a playlist
  /// can hold the same track twice. So this names the playlist and the position,
  /// with the song's id to notice a list that changed since it was browsed.
  static String _playlistTrackId(String playlistId, int index, String songId) =>
      '$_playlistTrackPrefix${Uri.encodeComponent(playlistId)}'
      '/$index/${Uri.encodeComponent(songId)}';

  static ({String playlistId, int index, String songId})? _parsePlaylistTrackId(
    String mediaId,
  ) {
    if (!mediaId.startsWith(_playlistTrackPrefix)) return null;
    final parts = mediaId.substring(_playlistTrackPrefix.length).split('/');
    if (parts.length != 3) return null;
    final index = int.tryParse(parts[1]);
    if (index == null) return null;
    return (
      playlistId: Uri.decodeComponent(parts[0]),
      index: index,
      songId: Uri.decodeComponent(parts[2]),
    );
  }

  /// The song a browse item plays, when it plays one.
  static String? _songIdOf(String mediaId) => mediaId.startsWith('song_')
      ? mediaId.substring(5)
      : _parsePlaylistTrackId(mediaId)?.songId;

  /// [android] decides how stored covers reach the media session (see
  /// [mediaSessionArtUri]); tests set it, everything else takes the platform's.
  FlaxAudioHandler(this._container, {bool? android})
    : _android = android ?? Platform.isAndroid {
    _init();
  }

  void _init() {
    AppLogger.i('AudioHandler', 'FlaxAudioHandler initialized');
    playbackState.add(
      _buildPlaybackState(
        isPlaying: false,
        hasSong: false,
        position: Duration.zero,
        buffering: false,
      ),
    );
    unawaited(
      _container.read(carConnectionServiceProvider).activateMediaSession(),
    );

    // Keep the Android Auto browse tree in step with the mode it shows. Every
    // refresh makes Android Auto reload each page, so it happens only when the
    // effective offline mode actually changes — not whenever one of its inputs
    // does — and changes landing together are folded into one.
    _browseOffline = _isOffline;
    _container.listen<bool>(isOfflineModeProvider, (_, _) => _onModeInput());
    _container.listen<bool>(isCarConnectedProvider, (_, _) => _onModeInput());
    // Offline mode is derived, and Riverpod tells its listeners it changed
    // only on a frame, which the phone does not draw while flax is in the
    // background. Its inputs notify at once, so losing signal on the drive
    // reaches the car without flax being opened.
    _container.listen(connectivityStreamProvider, (_, _) => _onModeInput());
    _container.listen<bool>(
      serverReachabilityProvider.select((r) => r.isReachable),
      (_, _) => _onModeInput(),
    );
    // Listening also starts the saved tab choice loading, before the car's
    // first browse asks for it. A change chosen on the phone reaches a car
    // that is already connected.
    _container.listen<List<AutoTab>>(androidAutoTabsProvider, (_, _) {
      notifyChildrenChanged(AudioService.browsableRootId);
      notifyChildrenChanged(kRootId);
    });
  }

  late bool _browseOffline;
  Timer? _browseRefresh;

  void _onModeInput() {
    _browseRefresh?.cancel();
    _browseRefresh = Timer(const Duration(milliseconds: 300), () {
      final bool offline;
      try {
        offline = _isOffline;
      } catch (_) {
        // The container went away while the refresh was pending.
        return;
      }
      if (offline == _browseOffline) return;
      _browseOffline = offline;
      AppLogger.i(
        'AudioHandler',
        'Browse tree now ${offline ? 'offline' : 'online'}',
      );
      notifyChildrenChanged(AudioService.browsableRootId);
      notifyChildrenChanged(kRootId);
      notifyChildrenChanged(kRecentNode);
      notifyChildrenChanged(kArtistsNode);
      notifyChildrenChanged(kAlbumsNode);
      notifyChildrenChanged(kPlaylistsNode);
      notifyChildrenChanged(kFavoritesNode);
    });
  }

  /// Size requested for Now Playing art; a step in [coverSizeSteps], so a
  /// stored cover is found under the same name.
  static const _nowPlayingArtSize = 768;

  /// Art for the media session's Now Playing item: the cover on disk when
  /// there is one, nothing while offline, and otherwise the server — except on
  /// Android, which waits for [_useStoredNowPlayingArt] to store it.
  ///
  /// Android Auto draws this as the background of its large view (left). It
  /// used to always be a server URL with a fresh salt, so it was never cached:
  /// with signal the view sat black until the download finished, without it
  /// the view stayed black — even for a downloaded album whose cover was on
  /// disk.
  ///
  /// On Android a server URL never goes out at all. Session metadata is open
  /// to every media controller, and the system logs art URIs it will not load,
  /// so it would hand out the request's login token; Android Auto's small card
  /// (right) does not load one either.
  String? _nowPlayingArt(Song song) {
    final id = song.coverArtId;
    if (id == null) return null;
    final local = CoverArtCache.knownPath(id, size: _nowPlayingArtSize);
    if (local != null) {
      return mediaSessionArtUri(local, android: _android).toString();
    }
    if (_isOffline || _android) return null;
    return _client?.getCoverArtUri(id, size: _nowPlayingArtSize).toString();
  }

  /// Settles the Now Playing art on the best stored cover, storing it at full
  /// size first when online.
  ///
  /// The track's own cover may be stored only as a thumbnail — the mini player
  /// stores one the moment a track plays — while the library sync stored the
  /// album's cover at the configured quality. When the track's copy is smaller
  /// than full size, the album's is used if it is larger, so the car does not
  /// draw a thumbnail full-screen while better art is on disk.
  Future<void> _useStoredNowPlayingArt(MediaItem item, Song song) async {
    final id = song.coverArtId;
    if (id == null) {
      _logNowPlayingArt(song, item.artUri);
      return;
    }
    StoredCover? best;
    var fromAlbum = false;
    try {
      final cache = _container.read(artCacheProvider);
      final client = _client;
      if (!_isOffline && client != null) {
        await CoverArtCache.storeForOffline(
          cache,
          coverArtId: id,
          size: _nowPlayingArtSize,
          url: client.getCoverArtUri(id, size: _nowPlayingArtSize),
        );
      }
      best = await CoverArtCache.findStored(
        cache,
        id,
        preferredSize: _nowPlayingArtSize,
      );
      if (best == null ||
          !CoverArtCache.isAtLeast(best.size, _nowPlayingArtSize)) {
        final albumCover = await _albumCoverArtId(song);
        if (albumCover != null && albumCover != id) {
          final album = await CoverArtCache.findStored(
            cache,
            albumCover,
            preferredSize: _nowPlayingArtSize,
          );
          if (album != null &&
              (best == null || CoverArtCache.isLarger(album.size, best.size))) {
            best = album;
            fromAlbum = true;
          }
        }
      }
    } catch (e) {
      // A cover lookup failing is no reason for anything else to.
      AppLogger.w('AudioHandler', 'Cover lookup failed for $id: $e');
    }
    final current = mediaItem.value;
    if (best == null || current == null || current.id != item.id) {
      _logNowPlayingArt(song, item.artUri);
      return;
    }
    final art = mediaSessionArtUri(best.file.path, android: _android);
    if (current.artUri != art) mediaItem.add(current.copyWith(artUri: art));
    _logNowPlayingArt(
      song,
      art,
      '${fromAlbum ? 'album' : 'track'} ${best.size ?? 'original'}',
    );
  }

  /// The cover id of [song]'s album, from the local library so it works
  /// offline.
  Future<String?> _albumCoverArtId(Song song) async {
    final albumId = song.albumId;
    final library = _library;
    if (albumId == null || library == null) return null;
    final album = await library
        .watchAlbum(albumId)
        .first
        .timeout(const Duration(seconds: 2));
    return album?.coverArtId;
  }

  void _logNowPlayingArt(Song song, Uri? art, [String? detail]) {
    final source = art == null
        ? 'none'
        : (isStoredArt(art) ? 'disk' : 'server');
    AppLogger.i(
      'AudioHandler',
      'Now Playing art for ${song.id}: $source'
          '${detail == null ? '' : ' ($detail)'}',
    );
  }

  /// Waits for the player's saved-queue restore, if the player exists yet.
  Future<void> _waitForPlayerRestore() async {
    if (!_container.exists(playerProvider)) return;
    await _player.waitForRestore();
  }

  /// What Android Auto and the system media controls offer to resume: the
  /// track the queue is on. They ask through audio_service's resumption root.
  Future<List<MediaItem>> _resumptionItems() async {
    await _waitForPlayerRestore();
    if (!_container.exists(playerProvider)) return const [];
    final song = _container.read(playerProvider).currentSong;
    if (song == null) return const [];
    return [songToMediaItem(song, coverArtUrl: _nowPlayingArt(song))];
  }

  Future<void> _prepareFallbackMedia() async {
    final library = _library;
    final client = _client;
    if (library == null || client == null) return;

    // The saved queue is what should show; this fallback is for when there is
    // none. Running it before the restore finished put a different track on
    // the car's Now Playing panel first.
    await _waitForPlayerRestore();
    if (mediaItem.value != null) return;
    if (_container.exists(playerProvider) &&
        _container.read(playerProvider).currentSong != null) {
      updateFromPlayerState(_container.read(playerProvider));
      return;
    }

    try {
      if (_isOffline) {
        final downloadedSongs = await library.getDownloadedSongs();
        if (downloadedSongs.isNotEmpty) {
          final first = downloadedSongs.first;
          final artUrl = _nowPlayingArt(first);
          final item = withQueuePosition(
            songToMediaItem(first, coverArtUrl: artUrl, forNowPlaying: true),
            0,
            downloadedSongs.length,
          );
          mediaItem.add(item);
          unawaited(_useStoredNowPlayingArt(item, first));
          queue.add(songsToQueue(downloadedSongs, coverArtUrl: artUrl));
          playbackState.add(
            _buildPlaybackState(
              isPlaying: false,
              hasSong: true,
              position: Duration.zero,
              buffering: false,
              queueIndex: 0,
            ),
          );
          return;
        }
      }

      final newestAlbums = await library
          .watchAlbumList(const AlbumListQuery(AlbumListType.newest))
          .first;
      if (newestAlbums.isNotEmpty) {
        final songs = await library
            .watchAlbumSongs(newestAlbums.first.id)
            .first;
        if (songs.isNotEmpty) {
          final first = songs.first;
          final artUrl = _nowPlayingArt(first);
          final item = withQueuePosition(
            songToMediaItem(first, coverArtUrl: artUrl, forNowPlaying: true),
            0,
            songs.length,
          );
          mediaItem.add(item);
          unawaited(_useStoredNowPlayingArt(item, first));
          queue.add(songsToQueue(songs, coverArtUrl: artUrl));
          playbackState.add(
            _buildPlaybackState(
              isPlaying: false,
              hasSong: true,
              position: Duration.zero,
              buffering: false,
              queueIndex: 0,
            ),
          );
        }
      }
    } catch (e) {
      AppLogger.w('AudioHandler', 'Failed to prepare fallback media: $e');
    }
  }

  LibraryRepository? get _library => _container.read(libraryRepositoryProvider);
  SubsonicClient? get _client => _container.read(subsonicClientProvider);
  PlayerNotifier get _player => _container.read(playerProvider.notifier);

  /// Reissues the queue with stored covers, unless it has moved on since.
  Future<void> _refineQueueArt(List<MediaItem> items, List<String> ids) async {
    final index = await _recentCoverIndex();
    if (index == null) return;
    final current = queue.value.map((m) => m.id).toList();
    if (!const ListEquality().equals(current, ids)) return;
    try {
      final offline = _isOffline;
      queue.add([
        for (final item in items) _withLocalArt(item, index, offline: offline),
      ]);
    } catch (_) {
      // The container went away while the index was being read.
    }
  }

  /// Synchronizes playback state from [PlayerNotifier] to the car media session.
  void updateFromPlayerState(PlayerState state) {
    final song = state.currentSong;
    final client = _client;

    if (song != null) {
      var item = songToMediaItem(
        song,
        coverArtUrl: _nowPlayingArt(song),
        forNowPlaying: true,
      );
      final index = state.queueIndex;
      if (index >= 0 && index < state.queue.length) {
        item = withQueuePosition(item, index, state.queue.length);
      }
      if (mediaItem.value?.id != item.id ||
          mediaItem.value?.rating != item.rating ||
          _queuePositionOf(mediaItem.value) != _queuePositionOf(item)) {
        // Keep art already upgraded to the stored cover for this track.
        final keepArt =
            mediaItem.value?.id == item.id &&
            isStoredArt(mediaItem.value?.artUri);
        final next = keepArt
            ? item.copyWith(artUri: mediaItem.value!.artUri)
            : item;
        mediaItem.add(next);
        if (!keepArt) unawaited(_useStoredNowPlayingArt(next, song));
      }
    } else {
      if (mediaItem.value != null) {
        mediaItem.add(null);
      }
    }

    // Map queue only when queue structure actually changes to avoid IPC thrashing on seek
    final currentQueueIds = queue.value.map((m) => m.id).toList();
    final newQueueIds = state.queue.map((s) => 'song_${s.id}').toList();
    if (!const ListEquality().equals(currentQueueIds, newQueueIds)) {
      final queueItems = [
        for (final (i, s) in state.queue.indexed)
          withQueuePosition(
            songToQueueItem(
              s,
              coverArtUrl: client != null && s.coverArtId != null
                  ? client.getCoverArtUri(s.coverArtId!, size: 300).toString()
                  : null,
            ),
            i,
            state.queue.length,
          ),
      ];
      final offline = _isOffline;
      final index = _coverIndex;
      queue.add([
        for (final item in queueItems)
          _withLocalArt(item, index, offline: offline),
      ]);
      // Not read yet: this has to answer now, so the art follows.
      if (index == null) {
        unawaited(_refineQueueArt(queueItems, newQueueIds));
      }
    }

    playbackState.add(
      _buildPlaybackState(
        isPlaying: state.isPlaying,
        hasSong: song != null,
        position: state.position,
        buffering: state.buffering,
        queueIndex: state.queueIndex,
        shuffle: state.shuffle,
        repeatMode: state.repeatMode,
        starred: song?.starred ?? false,
      ),
    );
  }

  static const _actionToggleFavorite = 'toggleFavorite';
  static const _actionToggleShuffle = 'toggleShuffle';

  PlaybackState _buildPlaybackState({
    required bool isPlaying,
    required bool hasSong,
    required Duration position,
    required bool buffering,
    int? queueIndex,
    bool shuffle = false,
    RepeatMode repeatMode = RepeatMode.off,
    bool starred = false,
  }) {
    final customControls = <MediaControl>[
      if (hasSong)
        MediaControl.custom(
          androidIcon: starred
              ? 'drawable/ic_action_favorite_filled'
              : 'drawable/ic_action_favorite_border',
          label: starred ? 'Favorite' : 'Add to Favorites',
          name: _actionToggleFavorite,
        ),
      if (hasSong)
        MediaControl.custom(
          androidIcon: shuffle
              ? 'drawable/ic_action_shuffle_on'
              : 'drawable/ic_action_shuffle_off',
          label: shuffle ? 'Shuffle On' : 'Shuffle Off',
          name: _actionToggleShuffle,
        ),
    ];

    return PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        if (isPlaying) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
        ...customControls,
      ],
      systemActions: const {
        MediaAction.play,
        MediaAction.pause,
        MediaAction.stop,
        MediaAction.skipToNext,
        MediaAction.skipToPrevious,
        MediaAction.skipToQueueItem,
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
        MediaAction.setShuffleMode,
        MediaAction.setRepeatMode,
        MediaAction.playFromMediaId,
        MediaAction.playFromSearch,
        MediaAction.prepare,
        MediaAction.prepareFromMediaId,
        MediaAction.prepareFromSearch,
        MediaAction.custom,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: buffering
          ? AudioProcessingState.buffering
          : (hasSong
                ? AudioProcessingState.ready
                : (Platform.isAndroid
                      ? AudioProcessingState.ready
                      : AudioProcessingState.idle)),
      playing: isPlaying,
      updatePosition: position,
      bufferedPosition: position,
      speed: 1.0,
      queueIndex: queueIndex,
      shuffleMode: shuffle
          ? AudioServiceShuffleMode.all
          : AudioServiceShuffleMode.none,
      repeatMode: repeatMode == RepeatMode.one
          ? AudioServiceRepeatMode.one
          : (repeatMode == RepeatMode.all
                ? AudioServiceRepeatMode.all
                : AudioServiceRepeatMode.none),
    );
  }

  // ── Android Auto MediaBrowserService Hierarchy ─────────────────────────────

  final Map<String, BehaviorSubject<Map<String, dynamic>>> _childrenSubjects =
      {};

  @override
  ValueStream<Map<String, dynamic>> subscribeToChildren(String parentMediaId) {
    return _childrenSubjects.putIfAbsent(
      parentMediaId,
      () => BehaviorSubject<Map<String, dynamic>>(),
    );
  }

  void notifyChildrenChanged(String parentMediaId) {
    final subject = _childrenSubjects[parentMediaId];
    if (subject != null) {
      subject.add(<String, dynamic>{});
    }
  }

  /// How long one read of the cover index stands. A cover stored since is still
  /// found through [CoverArtCache.knownPath].
  static const _coverIndexMaxAge = Duration(minutes: 5);

  CoverIndex? _coverIndex;
  DateTime? _coverIndexAt;
  Future<CoverIndex?>? _coverIndexRead;

  /// The cover index, for art on every row of a page: one lookup per row would
  /// be thousands on a long playlist. Null when it can't be read.
  Future<CoverIndex?> _recentCoverIndex() async {
    final at = _coverIndexAt;
    if (at != null && DateTime.now().difference(at) < _coverIndexMaxAge) {
      return _coverIndex;
    }
    return _coverIndexRead ??= _readCoverIndex().whenComplete(
      () => _coverIndexRead = null,
    );
  }

  Future<CoverIndex?> _readCoverIndex() async {
    try {
      // Bounded: the car is waiting on this page, and rows without stored art
      // beat a spinner.
      _coverIndex = await _container
          .read(coverIndexReaderProvider)()
          .timeout(const Duration(seconds: 3));
      _coverIndexAt = DateTime.now();
    } catch (e) {
      AppLogger.w('AudioHandler', 'Could not read the cover index: $e');
    }
    return _coverIndex;
  }

  static bool _isRemoteArt(Uri? art) =>
      art != null && (art.isScheme('http') || art.isScheme('https'));

  /// [item] with its art on this device when it is stored there.
  ///
  /// Every row leaves here. A server URL handed to Android Auto is fetched by
  /// Android Auto, which knows nothing of offline mode, so offline a row carries
  /// a stored cover or a placeholder and never a URL. Online, the stored cover
  /// still saves the server the work, and the URL is for covers not yet stored.
  MediaItem _withLocalArt(
    MediaItem item,
    CoverIndex? index, {
    required bool offline,
  }) {
    final art = item.artUri;
    if (!_isRemoteArt(art)) return item;
    final coverId = art!.path.endsWith('/rest/getCoverArt')
        ? art.queryParameters['id']
        : null;
    final String? stored;
    if (coverId != null) {
      final size = int.tryParse(art.queryParameters['size'] ?? '');
      stored = index == null
          ? CoverArtCache.knownPath(coverId, size: size)
          : CoverArtCache.findIn(
                  index,
                  coverId,
                  preferredSize: size,
                )?.file.path ??
                CoverArtCache.knownPath(coverId, size: size);
    } else {
      // An artist photo, which has a URL of its own and is stored under it.
      stored = index?.fileOf(art.toString())?.path;
    }
    if (stored != null) {
      return item.copyWith(
        artUri: mediaSessionArtUri(stored, android: _android),
      );
    }
    return offline ? item.copyWith(artUri: _placeholderArt(item.id)) : item;
  }

  /// What a row shows offline when its cover isn't on the device.
  static Uri _placeholderArt(String mediaId) {
    if (mediaId.startsWith('album')) return _icAlbumCollection;
    if (mediaId.startsWith('artist')) return _icArtistAvatar;
    return _icMusicNote;
  }

  Future<List<MediaItem>> _withLocalArtAll(List<MediaItem> items) async {
    if (!items.any((item) => _isRemoteArt(item.artUri))) return items;
    final index = await _recentCoverIndex();
    final offline = _isOffline;
    return [
      for (final item in items) _withLocalArt(item, index, offline: offline),
    ];
  }

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async => _withLocalArtAll(await _loadChildren(parentMediaId));

  Future<List<MediaItem>> _loadChildren(String parentMediaId) async {
    AppLogger.i('AudioHandler', 'Browse request: $parentMediaId');
    if (parentMediaId == AudioService.recentRootId) {
      final items = await _resumptionItems();
      AppLogger.i('AudioHandler', 'Resumption: ${items.length} item(s)');
      return items;
    }
    _container.read(isCarConnectedProvider.notifier).setCarConnected(true);
    unawaited(
      _container.read(carConnectionServiceProvider).activateMediaSession(),
    );

    if (mediaItem.value == null) {
      unawaited(_prepareFallbackMedia());
    }

    if (parentMediaId == AudioService.browsableRootId ||
        parentMediaId == kRootId ||
        parentMediaId == '/' ||
        parentMediaId.isEmpty) {
      return _getRootCategories(await _rootTabs());
    }

    final library = _library;
    final client = _client;

    if (library == null || client == null) {
      return const [];
    }

    try {
      switch (parentMediaId) {
        case kRecentNode:
          if (_isOffline) {
            final albums = await library
                .watchDownloadedAlbums(
                  query: const AlbumListQuery(AlbumListType.newest),
                )
                .first;
            AppLogger.i(
              'AudioHandler',
              'kRecentNode (offline): returning ${albums.length} albums',
            );
            return albums
                .take(30)
                .map((a) => albumToMediaItem(a, client))
                .toList();
          }

          final albums = await library
              .watchAlbumList(const AlbumListQuery(AlbumListType.newest))
              .first;
          if (albums.isEmpty) {
            unawaited(() async {
              try {
                await library.refreshAlbumList(
                  const AlbumListQuery(AlbumListType.newest),
                );
                notifyChildrenChanged(kRecentNode);
              } catch (e) {
                AppLogger.w(
                  'AudioHandler',
                  'refreshAlbumList(newest) background failed: $e',
                );
              }
            }());
          }
          return albums
              .take(30)
              .map((a) => albumToMediaItem(a, client))
              .toList();

        case kArtistsNode:
          if (_isOffline) {
            final artists = await library.watchDownloadedArtists().first;
            final starredArtists = artists.where((a) => a.starred).toList();

            if (artists.length <= 60) {
              AppLogger.i(
                'AudioHandler',
                'kArtistsNode (offline <=60): returning ${artists.length} items',
              );
              return artists.map((a) => artistToMediaItem(a, client)).toList();
            }

            final items = <MediaItem>[];
            final firstStarred = starredArtists.isNotEmpty
                ? starredArtists.first
                : null;
            final starredArtUri = firstStarred?.coverArtId != null
                ? client.getCoverArtUri(firstStarred!.coverArtId!, size: 400)
                : (firstStarred?.imageUrl != null
                      ? Uri.tryParse(firstStarred!.imageUrl!)
                      : _icFavoriteHeart);

            items.add(
              MediaItem(
                id: 'artists_starred',
                title: '❤️ Favorite Artists',
                displayTitle: '❤️ Favorite Artists',
                displaySubtitle: starredArtists.isNotEmpty
                    ? '${starredArtists.length} ${starredArtists.length == 1 ? 'artist' : 'artists'}'
                    : '0 artists',
                artUri: starredArtUri,
                playable: false,
                extras: const {
                  AndroidContentStyle.browsableHintKey:
                      AndroidContentStyle.gridItemHintValue,
                },
              ),
            );

            final letterCounts = <String, int>{};
            for (final a in artists) {
              final name = (a.sortName ?? a.name).trim();
              final char = name.isNotEmpty ? name[0].toUpperCase() : '#';
              final key = RegExp(r'[A-Z]').hasMatch(char) ? char : '#';
              letterCounts[key] = (letterCounts[key] ?? 0) + 1;
            }

            final sortedKeys = letterCounts.keys.toList()
              ..sort((a, b) {
                if (a == '#') return 1;
                if (b == '#') return -1;
                return a.compareTo(b);
              });

            for (final letter in sortedKeys) {
              final count = letterCounts[letter]!;
              final firstArtistInLetter = artists.firstWhereOrNull((a) {
                final name = (a.sortName ?? a.name).trim();
                if (name.isEmpty) return letter == '#';
                final char = name[0].toUpperCase();
                if (letter == '#') return !RegExp(r'[A-Z]').hasMatch(char);
                return char == letter;
              });
              final letterArtUri = firstArtistInLetter?.coverArtId != null
                  ? client.getCoverArtUri(
                      firstArtistInLetter!.coverArtId!,
                      size: 400,
                    )
                  : (firstArtistInLetter?.imageUrl != null
                        ? Uri.tryParse(firstArtistInLetter!.imageUrl!)
                        : _icArtistAvatar);

              items.add(
                MediaItem(
                  id: 'artists_letter_$letter',
                  title: letter,
                  displayTitle: letter,
                  displaySubtitle:
                      '$count ${count == 1 ? 'artist' : 'artists'}',
                  artUri: letterArtUri,
                  playable: false,
                  extras: const {
                    AndroidContentStyle.browsableHintKey:
                        AndroidContentStyle.gridItemHintValue,
                  },
                ),
              );
            }

            AppLogger.i(
              'AudioHandler',
              'kArtistsNode (offline >60): returning ${items.length} letter/favorite categories',
            );
            return items;
          }

          final artists = await library.watchArtists().first;
          if (artists.isEmpty) {
            unawaited(() async {
              try {
                await library.syncAnnotations();
                await library.refreshArtists();
                notifyChildrenChanged(kArtistsNode);
              } catch (e) {
                AppLogger.w(
                  'AudioHandler',
                  'refreshArtists background failed: $e',
                );
              }
            }());
          }

          final starredArtists = artists.where((a) => a.starred).toList();

          if (artists.length <= 60) {
            AppLogger.i(
              'AudioHandler',
              'kArtistsNode (<=60): returning ${artists.length} items',
            );
            return artists.map((a) => artistToMediaItem(a, client)).toList();
          }

          // If library has many artists (> 60), group by A-Z index to stay safely
          // under Android's 1MB Binder IPC transaction limit and avoid driver distraction.
          final items = <MediaItem>[];

          final firstStarred = starredArtists.isNotEmpty
              ? starredArtists.first
              : null;
          final starredArtUri = firstStarred?.coverArtId != null
              ? client.getCoverArtUri(firstStarred!.coverArtId!, size: 400)
              : (firstStarred?.imageUrl != null
                    ? Uri.tryParse(firstStarred!.imageUrl!)
                    : _icFavoriteHeart);

          // ALWAYS show Favorite Artists at the top of the Artists tab
          items.add(
            MediaItem(
              id: 'artists_starred',
              title: '❤️ Favorite Artists',
              displayTitle: '❤️ Favorite Artists',
              displaySubtitle: starredArtists.isNotEmpty
                  ? '${starredArtists.length} ${starredArtists.length == 1 ? 'artist' : 'artists'}'
                  : '0 artists',
              artUri: starredArtUri,
              playable: false,
              extras: const {
                AndroidContentStyle.browsableHintKey:
                    AndroidContentStyle.gridItemHintValue,
              },
            ),
          );

          final letterCounts = <String, int>{};
          for (final a in artists) {
            final name = (a.sortName ?? a.name).trim();
            final char = name.isNotEmpty ? name[0].toUpperCase() : '#';
            final key = RegExp(r'[A-Z]').hasMatch(char) ? char : '#';
            letterCounts[key] = (letterCounts[key] ?? 0) + 1;
          }

          final sortedKeys = letterCounts.keys.toList()
            ..sort((a, b) {
              if (a == '#') return 1;
              if (b == '#') return -1;
              return a.compareTo(b);
            });

          for (final letter in sortedKeys) {
            final count = letterCounts[letter]!;
            final firstArtistInLetter = artists.firstWhereOrNull((a) {
              final name = (a.sortName ?? a.name).trim();
              if (name.isEmpty) return letter == '#';
              final char = name[0].toUpperCase();
              if (letter == '#') return !RegExp(r'[A-Z]').hasMatch(char);
              return char == letter;
            });
            final letterArtUri = firstArtistInLetter?.coverArtId != null
                ? client.getCoverArtUri(
                    firstArtistInLetter!.coverArtId!,
                    size: 400,
                  )
                : (firstArtistInLetter?.imageUrl != null
                      ? Uri.tryParse(firstArtistInLetter!.imageUrl!)
                      : _icArtistAvatar);

            items.add(
              MediaItem(
                id: 'artists_letter_$letter',
                title: letter,
                displayTitle: letter,
                displaySubtitle: '$count ${count == 1 ? 'artist' : 'artists'}',
                artUri: letterArtUri,
                playable: false,
                extras: const {
                  AndroidContentStyle.browsableHintKey:
                      AndroidContentStyle.gridItemHintValue,
                },
              ),
            );
          }

          AppLogger.i(
            'AudioHandler',
            'kArtistsNode (>60): returning ${items.length} letter/favorite categories',
          );
          return items;

        case kAlbumsNode:
          final downloadedAlbums = await library.watchDownloadedAlbums().first;
          Uri? downloadedArt;
          for (final a in downloadedAlbums) {
            if (a.coverArtId != null) {
              downloadedArt = client.getCoverArtUri(a.coverArtId!, size: 400);
              break;
            }
          }
          downloadedArt ??= _icMusicNote;

          final allArt =
              downloadedAlbums.isNotEmpty &&
                  downloadedAlbums.first.coverArtId != null
              ? client.getCoverArtUri(
                  downloadedAlbums.first.coverArtId!,
                  size: 400,
                )
              : _icAlbumCollection;
          final recentArt = _isOffline ? downloadedArt : _icMusicNote;
          final recentlyPlayedArt = recentArt;
          final randomArt = allArt;
          final mostPlayedArt = recentArt;
          final starredArt = _icFavoriteHeart;
          final topRatedArt = _icStarRating;

          return [
            MediaItem(
              id: 'albums_section_all',
              title: 'All',
              displayTitle: 'All',
              displaySubtitle: _isOffline
                  ? 'All downloaded albums'
                  : 'Alphabetical discography',
              artUri: allArt,
              playable: false,
              extras: const {
                AndroidContentStyle.browsableHintKey:
                    AndroidContentStyle.gridItemHintValue,
              },
            ),
            MediaItem(
              id: 'albums_section_recentlyAdded',
              title: 'Recently Added',
              displayTitle: 'Recently Added',
              displaySubtitle: _isOffline
                  ? 'Newest offline additions'
                  : 'Newest additions',
              artUri: recentArt,
              playable: false,
              extras: const {
                AndroidContentStyle.browsableHintKey:
                    AndroidContentStyle.gridItemHintValue,
              },
            ),
            MediaItem(
              id: 'albums_section_recentlyPlayed',
              title: 'Recently Played',
              displayTitle: 'Recently Played',
              displaySubtitle: 'Recently listened',
              artUri: recentlyPlayedArt,
              playable: false,
              extras: const {
                AndroidContentStyle.browsableHintKey:
                    AndroidContentStyle.gridItemHintValue,
              },
            ),
            MediaItem(
              id: 'albums_section_random',
              title: 'Random',
              displayTitle: 'Random',
              displaySubtitle: 'Surprise mix',
              artUri: randomArt,
              playable: false,
              extras: const {
                AndroidContentStyle.browsableHintKey:
                    AndroidContentStyle.gridItemHintValue,
              },
            ),
            MediaItem(
              id: 'albums_section_mostPlayed',
              title: 'Most Played',
              displayTitle: 'Most Played',
              displaySubtitle: 'Frequently listened',
              artUri: mostPlayedArt,
              playable: false,
              extras: const {
                AndroidContentStyle.browsableHintKey:
                    AndroidContentStyle.gridItemHintValue,
              },
            ),
            MediaItem(
              id: 'albums_section_favorites',
              title: '❤️ Favorites',
              displayTitle: '❤️ Favorites',
              displaySubtitle: _isOffline
                  ? 'Favorite downloaded albums'
                  : 'Favorite albums',
              artUri: starredArt,
              playable: false,
              extras: const {
                AndroidContentStyle.browsableHintKey:
                    AndroidContentStyle.gridItemHintValue,
              },
            ),
            MediaItem(
              id: 'albums_section_topRated',
              title: '⭐ Top Rated',
              displayTitle: '⭐ Top Rated',
              displaySubtitle: 'Highest rated albums',
              artUri: topRatedArt,
              playable: false,
              extras: const {
                AndroidContentStyle.browsableHintKey:
                    AndroidContentStyle.gridItemHintValue,
              },
            ),
            if (!_isOffline)
              MediaItem(
                id: 'albums_section_downloaded',
                title: 'Downloaded',
                displayTitle: 'Downloaded',
                displaySubtitle: 'Available offline',
                artUri: downloadedArt,
                playable: false,
                extras: const {
                  AndroidContentStyle.browsableHintKey:
                      AndroidContentStyle.gridItemHintValue,
                },
              ),
          ];

        case kPlaylistsNode:
          final playlists = _isOffline
              ? await library.watchDownloadedPlaylists().first
              : await _storedThenRefreshed(
                  kPlaylistsNode,
                  read: () => library.watchPlaylists().first,
                  refresh: library.refreshPlaylists,
                  fingerprint: (p) =>
                      '${p.id}|${p.name}|${p.songCount}|${p.duration}|'
                      '${p.coverArtId}',
                );
          return [for (final p in playlists) playlistToMediaItem(p, client)];

        case kFavoritesNode:
          if (_isOffline) {
            final starredAlbums = await library
                .watchDownloadedAlbums(
                  query: const AlbumListQuery(AlbumListType.starred),
                )
                .first;
            AppLogger.i(
              'AudioHandler',
              'kFavoritesNode (offline): returning ${starredAlbums.length} albums',
            );
            return starredAlbums
                .take(50)
                .map((a) => albumToMediaItem(a, client))
                .toList();
          }

          final starredAlbums = await library
              .watchAlbumList(const AlbumListQuery(AlbumListType.starred))
              .first;
          if (starredAlbums.isEmpty) {
            unawaited(() async {
              try {
                await library.syncAnnotations();
                await library.refreshAlbumList(
                  const AlbumListQuery(AlbumListType.starred),
                );
                notifyChildrenChanged(kFavoritesNode);
              } catch (e) {
                AppLogger.w(
                  'AudioHandler',
                  'refreshAlbumList(starred) background failed: $e',
                );
              }
            }());
          }
          return starredAlbums
              .take(50)
              .map((a) => albumToMediaItem(a, client))
              .toList();
      }

      // Dynamic sub-nodes (artists_starred, artists_letter_*, artist_{id}, album_{id}, playlist_{id})
      if (parentMediaId == 'artists_starred') {
        if (_isOffline) {
          final artists = await library.watchDownloadedArtists().first;
          final starred = artists.where((a) => a.starred).take(80).toList();
          AppLogger.i(
            'AudioHandler',
            'artists_starred (offline): returning ${starred.length} items',
          );
          return starred.map((a) => artistToMediaItem(a, client)).toList();
        }

        final artists = await library.watchArtists().first;
        final starred = artists.where((a) => a.starred).take(80).toList();
        if (starred.isEmpty) {
          unawaited(() async {
            try {
              await library.syncAnnotations();
              notifyChildrenChanged('artists_starred');
            } catch (_) {}
          }());
        }
        AppLogger.i(
          'AudioHandler',
          'artists_starred: returning ${starred.length} items',
        );
        return starred.map((a) => artistToMediaItem(a, client)).toList();
      }

      if (parentMediaId.startsWith('artists_letter_')) {
        final letter = parentMediaId.substring(15);
        if (_isOffline) {
          final artists = await library.watchDownloadedArtists().first;
          final matching = artists
              .where((a) {
                final name = (a.sortName ?? a.name).trim();
                if (name.isEmpty) return letter == '#';
                final char = name[0].toUpperCase();
                if (letter == '#') {
                  return !RegExp(r'[A-Z]').hasMatch(char);
                }
                return char == letter;
              })
              .take(80);
          AppLogger.i(
            'AudioHandler',
            'artists_letter_$letter (offline): returning ${matching.length} items',
          );
          return matching.map((a) => artistToMediaItem(a, client)).toList();
        }

        final artists = await library.watchArtists().first;
        final matching = artists
            .where((a) {
              final name = (a.sortName ?? a.name).trim();
              if (name.isEmpty) return letter == '#';
              final char = name[0].toUpperCase();
              if (letter == '#') {
                return !RegExp(r'[A-Z]').hasMatch(char);
              }
              return char == letter;
            })
            .take(80);
        AppLogger.i(
          'AudioHandler',
          'artists_letter_$letter: returning ${matching.length} items',
        );
        return matching.map((a) => artistToMediaItem(a, client)).toList();
      }

      if (parentMediaId.startsWith('albums_section_')) {
        final section = parentMediaId.substring(15);
        return await _getAlbumSection(section, library, client);
      }

      if (parentMediaId.startsWith('albums_letter_')) {
        final letter = parentMediaId.substring(14);
        if (_isOffline) {
          final albums = await library
              .watchDownloadedAlbums(
                query: const AlbumListQuery(AlbumListType.alphabeticalByName),
              )
              .first;
          final matching = albums
              .where((a) {
                final name = a.name.trim();
                if (name.isEmpty) return letter == '#';
                final char = name[0].toUpperCase();
                if (letter == '#') return !RegExp(r'[A-Z]').hasMatch(char);
                return char == letter;
              })
              .take(80);
          AppLogger.i(
            'AudioHandler',
            'albums_letter_$letter (offline): returning ${matching.length} items',
          );
          return matching.map((a) => albumToMediaItem(a, client)).toList();
        }

        final albums = await library
            .watchAlbumList(
              const AlbumListQuery(AlbumListType.alphabeticalByName),
            )
            .first;
        final matching = albums
            .where((a) {
              final name = a.name.trim();
              if (name.isEmpty) return letter == '#';
              final char = name[0].toUpperCase();
              if (letter == '#') return !RegExp(r'[A-Z]').hasMatch(char);
              return char == letter;
            })
            .take(80);
        AppLogger.i(
          'AudioHandler',
          'albums_letter_$letter: returning ${matching.length} items',
        );
        return matching.map((a) => albumToMediaItem(a, client)).toList();
      }

      if (parentMediaId.startsWith('artist_')) {
        final artistId = parentMediaId.substring(7);
        if (_isOffline) {
          final albums = await library
              .watchDownloadedArtistAlbums(artistId)
              .first;
          AppLogger.i(
            'AudioHandler',
            'artist_$artistId (offline): returning ${albums.length} albums',
          );
          return albums.map((a) => albumToMediaItem(a, client)).toList();
        }

        final albums = await library.watchArtistAlbums(artistId).first;
        if (albums.isEmpty) {
          unawaited(() async {
            try {
              await library.refreshArtist(artistId);
              notifyChildrenChanged(parentMediaId);
            } catch (e) {
              AppLogger.w(
                'AudioHandler',
                'refreshArtist background failed: $e',
              );
            }
          }());
        }
        AppLogger.i(
          'AudioHandler',
          'artist_$artistId: returning ${albums.length} albums',
        );
        return albums.map((a) => albumToMediaItem(a, client)).toList();
      }

      if (parentMediaId.startsWith('album_')) {
        final albumId = parentMediaId.substring(6);
        if (_isOffline) {
          final songs = await library.watchDownloadedAlbumSongs(albumId).first;
          AppLogger.i(
            'AudioHandler',
            'album_$albumId (offline): returning ${songs.length} songs',
          );
          return songs
              .map(
                (s) => songToMediaItem(
                  s,
                  coverArtUrl: s.coverArtId != null
                      ? client
                            .getCoverArtUri(s.coverArtId!, size: 300)
                            .toString()
                      : null,
                ),
              )
              .toList();
        }

        final songs = await library.watchAlbumSongs(albumId).first;
        if (songs.isEmpty) {
          unawaited(() async {
            try {
              await library.refreshAlbum(albumId);
              notifyChildrenChanged(parentMediaId);
            } catch (e) {
              AppLogger.w('AudioHandler', 'refreshAlbum background failed: $e');
            }
          }());
        }
        AppLogger.i(
          'AudioHandler',
          'album_$albumId: returning ${songs.length} songs',
        );
        return songs
            .map(
              (s) => songToMediaItem(
                s,
                coverArtUrl: s.coverArtId != null
                    ? client.getCoverArtUri(s.coverArtId!, size: 300).toString()
                    : null,
              ),
            )
            .toList();
      }

      if (parentMediaId.startsWith('playlist_')) {
        final playlistId = parentMediaId.substring(9);
        final songs = _isOffline
            ? await library.watchDownloadedPlaylistSongs(playlistId).first
            : await _storedThenRefreshed(
                parentMediaId,
                read: () => library.watchPlaylistSongs(playlistId).first,
                refresh: () => library.refreshPlaylist(playlistId),
                fingerprint: (s) => s.id,
              );
        return [
          for (final (index, s) in songs.indexed)
            songToMediaItem(
              s,
              coverArtUrl: s.coverArtId != null
                  ? client.getCoverArtUri(s.coverArtId!, size: 300).toString()
                  : null,
            ).copyWith(id: _playlistTrackId(playlistId, index, s.id)),
        ];
      }
    } catch (e, st) {
      AppLogger.e(
        'AudioHandler',
        'Error in getChildren for $parentMediaId',
        error: e,
        stackTrace: st,
      );
    }

    return const [];
  }

  /// A list the server can change without the library sync noticing, as the
  /// phone's playlist screens have it: the stored copy at once, and a refresh
  /// behind it that reloads the page if it changed anything. With nothing
  /// stored there is nothing to show, so this waits a moment for the refresh.
  Future<List<T>> _storedThenRefreshed<T>(
    String parentMediaId, {
    required Future<List<T>> Function() read,
    required Future<void> Function() refresh,
    required String Function(T) fingerprint,
  }) async {
    final stored = await read();
    final refreshing = refresh();
    if (stored.isEmpty) {
      try {
        await refreshing.timeout(const Duration(seconds: 3));
        return await read();
      } on TimeoutException {
        // Still on its way: the reload below brings it in when it arrives.
      }
    }
    unawaited(() async {
      try {
        await refreshing;
        final fresh = await read();
        if (!const ListEquality<String>().equals(
          stored.map(fingerprint).toList(),
          fresh.map(fingerprint).toList(),
        )) {
          notifyChildrenChanged(parentMediaId);
        }
      } catch (e) {
        AppLogger.w('AudioHandler', 'Refresh of $parentMediaId failed: $e');
      }
    }());
    return stored;
  }

  /// A playlist's tracks to play: in playlist order and, offline, only those on
  /// the device. The page was just browsed, so stored tracks are current enough.
  Future<List<Song>> _playlistQueue(
    LibraryRepository library,
    String playlistId,
  ) async {
    if (_isOffline) {
      return library.watchDownloadedPlaylistSongs(playlistId).first;
    }
    final stored = await library.watchPlaylistSongs(playlistId).first;
    if (stored.isNotEmpty) return stored;
    await library.refreshPlaylist(playlistId);
    return library.watchPlaylistSongs(playlistId).first;
  }

  @override
  Future<MediaItem?> getMediaItem(String mediaId) async {
    final item = await _loadMediaItem(mediaId);
    return item == null ? null : (await _withLocalArtAll([item])).single;
  }

  Future<MediaItem?> _loadMediaItem(String mediaId) async {
    final client = _client;
    final library = _library;
    if (client == null || library == null) return null;

    final songId = _songIdOf(mediaId);
    if (songId != null) {
      final song = await library.watchSong(songId).first;
      if (song != null) {
        return songToMediaItem(
          song,
          coverArtUrl: song.coverArtId != null
              ? client.getCoverArtUri(song.coverArtId!, size: 300).toString()
              : null,
        );
      }
    } else if (mediaId.startsWith('album_')) {
      final albumId = mediaId.substring(6);
      final album = await library.watchAlbum(albumId).first;
      if (album != null) {
        return albumToMediaItem(album, client);
      }
    } else if (mediaId.startsWith('artist_')) {
      final artistId = mediaId.substring(7);
      final artist = await library.watchArtist(artistId).first;
      if (artist != null) {
        return artistToMediaItem(artist, client);
      }
    }

    return null;
  }

  Future<List<MediaItem>> _getAlbumSection(
    String section,
    LibraryRepository library,
    SubsonicClient client,
  ) async {
    final listType = switch (section) {
      'recentlyAdded' => AlbumListType.newest,
      'recentlyPlayed' => AlbumListType.recent,
      'random' => AlbumListType.random,
      'mostPlayed' => AlbumListType.frequent,
      'favorites' => AlbumListType.starred,
      'topRated' => AlbumListType.highest,
      'downloaded' => AlbumListType.alphabeticalByName,
      _ => AlbumListType.alphabeticalByName,
    };

    if (_isOffline || section == 'downloaded') {
      final query = AlbumListQuery(listType);
      final albums = await library.watchDownloadedAlbums(query: query).first;
      AppLogger.i(
        'AudioHandler',
        'albums_section_$section (offline): returning ${albums.length} albums',
      );

      if (section == 'all' && albums.length > 60) {
        final letterCounts = <String, int>{};
        for (final a in albums) {
          final name = a.name.trim();
          final char = name.isNotEmpty ? name[0].toUpperCase() : '#';
          final key = RegExp(r'[A-Z]').hasMatch(char) ? char : '#';
          letterCounts[key] = (letterCounts[key] ?? 0) + 1;
        }

        final sortedKeys = letterCounts.keys.toList()
          ..sort((a, b) {
            if (a == '#') return 1;
            if (b == '#') return -1;
            return a.compareTo(b);
          });

        return sortedKeys.map((letter) {
          final count = letterCounts[letter]!;
          final firstAlbumInLetter = albums.firstWhereOrNull((a) {
            final name = a.name.trim();
            if (name.isEmpty) return letter == '#';
            final char = name[0].toUpperCase();
            if (letter == '#') return !RegExp(r'[A-Z]').hasMatch(char);
            return char == letter;
          });
          final letterArt = firstAlbumInLetter?.coverArtId != null
              ? client.getCoverArtUri(
                  firstAlbumInLetter!.coverArtId!,
                  size: 400,
                )
              : _icAlbumCollection;

          return MediaItem(
            id: 'albums_letter_$letter',
            title: letter,
            displayTitle: letter,
            displaySubtitle: '$count ${count == 1 ? 'album' : 'albums'}',
            artUri: letterArt,
            playable: false,
            extras: const {
              AndroidContentStyle.browsableHintKey:
                  AndroidContentStyle.gridItemHintValue,
            },
          );
        }).toList();
      }

      return albums.take(50).map((a) => albumToMediaItem(a, client)).toList();
    }

    final query = AlbumListQuery(listType);
    final albums = await library.watchAlbumList(query).first;

    if (albums.isEmpty && query.isCacheable) {
      unawaited(() async {
        try {
          if (section == 'favorites') {
            await library.syncAnnotations();
          }
          await library.refreshAlbumList(query);
          notifyChildrenChanged('albums_section_$section');
        } catch (e) {
          AppLogger.w(
            'AudioHandler',
            'refreshAlbumList($section) background failed: $e',
          );
        }
      }());
    }

    if (section == 'all' && albums.length > 60) {
      final letterCounts = <String, int>{};
      for (final a in albums) {
        final name = a.name.trim();
        final char = name.isNotEmpty ? name[0].toUpperCase() : '#';
        final key = RegExp(r'[A-Z]').hasMatch(char) ? char : '#';
        letterCounts[key] = (letterCounts[key] ?? 0) + 1;
      }

      final sortedKeys = letterCounts.keys.toList()
        ..sort((a, b) {
          if (a == '#') return 1;
          if (b == '#') return -1;
          return a.compareTo(b);
        });

      return sortedKeys.map((letter) {
        final count = letterCounts[letter]!;
        final firstAlbumInLetter = albums.firstWhereOrNull((a) {
          final name = a.name.trim();
          if (name.isEmpty) return letter == '#';
          final char = name[0].toUpperCase();
          if (letter == '#') return !RegExp(r'[A-Z]').hasMatch(char);
          return char == letter;
        });
        final letterArt = firstAlbumInLetter?.coverArtId != null
            ? client.getCoverArtUri(firstAlbumInLetter!.coverArtId!, size: 400)
            : _icAlbumCollection;

        return MediaItem(
          id: 'albums_letter_$letter',
          title: letter,
          displayTitle: letter,
          displaySubtitle: '$count ${count == 1 ? 'album' : 'albums'}',
          artUri: letterArt,
          playable: false,
          extras: const {
            AndroidContentStyle.browsableHintKey:
                AndroidContentStyle.gridItemHintValue,
          },
        );
      }).toList();
    }

    AppLogger.i(
      'AudioHandler',
      'albums_section_$section: returning ${albums.length} albums',
    );
    return albums.take(50).map((a) => albumToMediaItem(a, client)).toList();
  }

  /// The tabs chosen on the phone, once the saved choice has loaded.
  ///
  /// A headless start brings the handler up for the car's first browse, before
  /// the saved choice has been read; answering then would show the default
  /// tabs first. Bounded so a stuck read can never leave the car without tabs.
  Future<List<AutoTab>> _rootTabs() {
    return _container
        .read(androidAutoTabsProvider.notifier)
        .loaded
        .timeout(
          const Duration(seconds: 2),
          onTimeout: () => _container.read(androidAutoTabsProvider),
        );
  }

  /// The root, shown by Android Auto as tabs across the top of its large view
  /// (left). It shows four root children at most, and only browsable ones, so
  /// [tabs] is capped at four and nothing playable belongs here.
  List<MediaItem> _getRootCategories(List<AutoTab> tabs) {
    final offline = _isOffline;
    MediaItem tab(
      String id,
      String title,
      Uri icon,
      String offlineSubtitle,
      int style,
    ) => MediaItem(
      id: id,
      title: title,
      displayTitle: title,
      displaySubtitle: offline ? offlineSubtitle : null,
      artUri: icon,
      playable: false,
      extras: {AndroidContentStyle.browsableHintKey: style},
    );

    return [
      for (final t in AndroidAutoTabsNotifier.normalize(tabs))
        switch (t) {
          AutoTab.recentlyAdded => tab(
            kRecentNode,
            'Recently Added',
            _icTabRecentlyAdded,
            'Downloaded · Newest additions',
            AndroidContentStyle.gridItemHintValue,
          ),
          AutoTab.artists => tab(
            kArtistsNode,
            'Artists',
            _icTabArtists,
            'Downloaded artists',
            AndroidContentStyle.gridItemHintValue,
          ),
          AutoTab.albums => tab(
            kAlbumsNode,
            'Albums',
            _icTabAlbums,
            'Downloaded albums & filters',
            AndroidContentStyle.gridItemHintValue,
          ),
          AutoTab.playlists => tab(
            kPlaylistsNode,
            'Playlists',
            _icTabPlaylists,
            'Downloaded playlists',
            AndroidContentStyle.listItemHintValue,
          ),
          AutoTab.favorites => tab(
            kFavoritesNode,
            'Favorites',
            _icTabFavorites,
            'Downloaded favorites',
            AndroidContentStyle.gridItemHintValue,
          ),
        },
    ];
  }

  // ── Playback & Selection Triggers ──────────────────────────────────────────

  @override
  Future<void> playMediaItem(MediaItem mediaItem) async {
    await playFromMediaId(mediaItem.id);
  }

  @override
  Future<void> playFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) async {
    AppLogger.i('AudioHandler', 'playFromMediaId: $mediaId');
    unawaited(
      _container.read(carConnectionServiceProvider).activateMediaSession(),
    );
    final library = _library;
    final client = _client;
    if (library == null) return;

    try {
      if (mediaId.startsWith('song_')) {
        final songId = mediaId.substring(5);
        // Asked for the track the queue is already on — what a resumption
        // item leads to — so resume it where it was rather than starting it
        // over as a new queue.
        await _player.waitForRestore();
        if (_container.read(playerProvider).currentSong?.id == songId) {
          await play();
          return;
        }
        final song = await library.watchSong(songId).first;
        if (song != null) {
          _announceStarting(song);

          if (song.albumId != null) {
            final albumSongs = _isOffline
                ? await library.watchDownloadedAlbumSongs(song.albumId!).first
                : await library.watchAlbumSongs(song.albumId!).first;
            final idx = albumSongs.indexWhere((s) => s.id == song.id);
            await _player.playTracks(
              albumSongs.isNotEmpty ? albumSongs : [song],
              initialIndex: idx >= 0 ? idx : 0,
            );
          } else {
            await _player.playTracks([song], initialIndex: 0);
          }
        }
      } else if (mediaId.startsWith('album_')) {
        final albumId = mediaId.substring(6);
        var songs = _isOffline
            ? await library.watchDownloadedAlbumSongs(albumId).first
            : await library.watchAlbumSongs(albumId).first;
        if (!_isOffline && songs.isEmpty) {
          try {
            await library.refreshAlbum(albumId);
            songs = await library.watchAlbumSongs(albumId).first;
          } catch (_) {}
          if (songs.isEmpty && client != null) {
            songs = await client.getAlbumSongs(albumId);
          }
        }
        if (songs.isNotEmpty) {
          await _player.playTracks(songs, initialIndex: 0);
        }
      } else if (mediaId.startsWith('artist_')) {
        final artistId = mediaId.substring(7);
        var albums = _isOffline
            ? await library.watchDownloadedArtistAlbums(artistId).first
            : await library.watchArtistAlbums(artistId).first;
        if (!_isOffline && albums.isEmpty) {
          try {
            await library.refreshArtist(artistId);
            albums = await library.watchArtistAlbums(artistId).first;
          } catch (_) {}
          if (albums.isEmpty && client != null) {
            albums = await client.getArtistAlbums(artistId);
          }
        }
        if (albums.isNotEmpty) {
          var firstAlbumSongs = _isOffline
              ? await library.watchDownloadedAlbumSongs(albums.first.id).first
              : await library.watchAlbumSongs(albums.first.id).first;
          if (!_isOffline && firstAlbumSongs.isEmpty && client != null) {
            firstAlbumSongs = await client.getAlbumSongs(albums.first.id);
          }
          if (firstAlbumSongs.isNotEmpty) {
            await _player.playTracks(firstAlbumSongs, initialIndex: 0);
          }
        }
      } else if (_parsePlaylistTrackId(mediaId) case final track?) {
        final songs = await _playlistQueue(library, track.playlistId);
        if (songs.isEmpty) return;
        // By position, since a track can be there twice; by id if the list has
        // moved since it was browsed.
        final index =
            track.index < songs.length && songs[track.index].id == track.songId
            ? track.index
            : max(songs.indexWhere((s) => s.id == track.songId), 0);
        _announceStarting(songs[index]);
        await _player.playTracks(songs, initialIndex: index);
      } else if (mediaId.startsWith('playlist_')) {
        final songs = await _playlistQueue(library, mediaId.substring(9));
        if (songs.isNotEmpty) {
          await _player.playTracks(songs, initialIndex: 0);
        }
      } else if (mediaId == kFavoritesNode) {
        final starredAlbums = _isOffline
            ? await library
                  .watchDownloadedAlbums(
                    query: const AlbumListQuery(AlbumListType.starred),
                  )
                  .first
            : await library
                  .watchAlbumList(const AlbumListQuery(AlbumListType.starred))
                  .first;
        if (starredAlbums.isNotEmpty) {
          final songs = _isOffline
              ? await library
                    .watchDownloadedAlbumSongs(starredAlbums.first.id)
                    .first
              : await library.watchAlbumSongs(starredAlbums.first.id).first;
          if (songs.isNotEmpty) {
            await _player.playTracks(songs, initialIndex: 0);
          }
        }
      } else if (mediaId.startsWith('albums_section_')) {
        final section = mediaId.substring(15);
        if (client != null) {
          final items = await _getAlbumSection(section, library, client);
          if (items.isNotEmpty) {
            await playFromMediaId(items.first.id);
          }
        }
      } else if (mediaId.startsWith('albums_letter_')) {
        final items = await getChildren(mediaId);
        if (items.isNotEmpty) {
          await playFromMediaId(items.first.id);
        }
      }
    } catch (e, st) {
      AppLogger.e(
        'AudioHandler',
        'Failed to play from mediaId $mediaId',
        error: e,
        stackTrace: st,
      );
    }
  }

  /// Shows [song] as starting, so the car responds before the player does.
  void _announceStarting(Song song) {
    final item = songToMediaItem(
      song,
      coverArtUrl: _nowPlayingArt(song),
      forNowPlaying: true,
    );
    mediaItem.add(item);
    unawaited(_useStoredNowPlayingArt(item, song));
    playbackState.add(
      _buildPlaybackState(
        isPlaying: true,
        hasSong: true,
        position: Duration.zero,
        buffering: true,
      ),
    );
  }

  @override
  Future<List<MediaItem>> search(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    AppLogger.i(
      'AudioHandler',
      'Voice/Text search query: $query (offline: $_isOffline)',
    );
    final library = _library;
    final client = _client;
    if (library == null || client == null || query.trim().isEmpty) {
      return const [];
    }

    try {
      final matchingSongs = _isOffline
          ? await library.watchDownloadedSongSearch(query, limit: 20).first
          : await library.watchSongSearch(query, limit: 20).first;
      if (matchingSongs.isNotEmpty) {
        await _player.playTracks(matchingSongs, initialIndex: 0);
        return await _withLocalArtAll(
          matchingSongs
              .map(
                (s) => songToMediaItem(
                  s,
                  coverArtUrl: s.coverArtId != null
                      ? client
                            .getCoverArtUri(s.coverArtId!, size: 300)
                            .toString()
                      : null,
                ),
              )
              .toList(),
        );
      }

      final matchingAlbums = await library
          .watchAlbumSearch(query, limit: 5)
          .first;
      if (matchingAlbums.isNotEmpty) {
        final songs = await library
            .watchAlbumSongs(matchingAlbums.first.id)
            .first;
        if (songs.isNotEmpty) {
          await _player.playTracks(songs, initialIndex: 0);
          return await _withLocalArtAll(
            matchingAlbums.map((a) => albumToMediaItem(a, client)).toList(),
          );
        }
      }
    } catch (e, st) {
      AppLogger.e(
        'AudioHandler',
        'Search playback failed for $query',
        error: e,
        stackTrace: st,
      );
    }
    return const [];
  }

  // ── Transport Controls ─────────────────────────────────────────────────────

  @override
  Future<void> prepare() async {
    AppLogger.i('AudioHandler', 'prepare called from platform');
    unawaited(
      _container.read(carConnectionServiceProvider).activateMediaSession(),
    );
    if (mediaItem.value == null) {
      await _prepareFallbackMedia();
    }
  }

  @override
  Future<void> prepareFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) async {
    AppLogger.i('AudioHandler', 'prepareFromMediaId: $mediaId');
    unawaited(
      _container.read(carConnectionServiceProvider).activateMediaSession(),
    );
    final library = _library;
    if (library == null) return;

    try {
      final songId = _songIdOf(mediaId);
      if (songId != null) {
        final song = await library.watchSong(songId).first;
        if (song != null) {
          final item = songToMediaItem(
            song,
            coverArtUrl: _nowPlayingArt(song),
            forNowPlaying: true,
          );
          mediaItem.add(item);
          unawaited(_useStoredNowPlayingArt(item, song));
          playbackState.add(
            _buildPlaybackState(
              isPlaying: false,
              hasSong: true,
              position: Duration.zero,
              buffering: false,
            ),
          );
        }
      } else if (mediaId.startsWith('album_')) {
        final albumId = mediaId.substring(6);
        final songs = _isOffline
            ? await library.watchDownloadedAlbumSongs(albumId).first
            : await library.watchAlbumSongs(albumId).first;
        if (songs.isNotEmpty) {
          final first = songs.first;
          final artUrl = _nowPlayingArt(first);
          final item = withQueuePosition(
            songToMediaItem(first, coverArtUrl: artUrl, forNowPlaying: true),
            0,
            songs.length,
          );
          mediaItem.add(item);
          unawaited(_useStoredNowPlayingArt(item, first));
          queue.add(songsToQueue(songs, coverArtUrl: artUrl));
          playbackState.add(
            _buildPlaybackState(
              isPlaying: false,
              hasSong: true,
              position: Duration.zero,
              buffering: false,
              queueIndex: 0,
            ),
          );
        }
      }
    } catch (e) {
      AppLogger.w('AudioHandler', 'prepareFromMediaId failed: $e');
    }
  }

  @override
  Future<void> prepareFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    AppLogger.i('AudioHandler', 'prepareFromSearch: $query');
    unawaited(
      _container.read(carConnectionServiceProvider).activateMediaSession(),
    );
  }

  @override
  Future<void> prepareFromUri(Uri uri, [Map<String, dynamic>? extras]) async {
    AppLogger.i('AudioHandler', 'prepareFromUri: $uri');
    unawaited(
      _container.read(carConnectionServiceProvider).activateMediaSession(),
    );
  }

  @override
  Future<void> play() async {
    AppLogger.i('AudioHandler', 'Play requested from the media session');
    if (_container.exists(playerProvider)) _player.notePlayRequested();
    // Audio focus is the player's to ask for, as it starts playing: asked
    // here as well, a refusal went unheeded and played under a call.
    unawaited(
      _container.read(carConnectionServiceProvider).activateMediaSession(),
    );
    // Android Auto resumes on reconnect, often before the saved queue is back.
    // Deciding there is nothing to resume then started other music instead.
    await _player.waitForRestore();
    final state = _container.read(playerProvider);
    if (state.currentSong == null || state.queue.isEmpty) {
      final library = _library;
      if (library != null) {
        if (_isOffline) {
          final downloaded = await library.getDownloadedSongs();
          if (downloaded.isNotEmpty) {
            PlaybackTrace.record('nothing to resume; playing downloads');
            await _player.playTracks(downloaded, initialIndex: 0);
            return;
          }
        } else {
          final albums = await library
              .watchAlbumList(const AlbumListQuery(AlbumListType.newest))
              .first;
          if (albums.isNotEmpty) {
            final songs = await library.watchAlbumSongs(albums.first.id).first;
            if (songs.isNotEmpty) {
              PlaybackTrace.record('nothing to resume; playing newest album');
              await _player.playTracks(songs, initialIndex: 0);
              return;
            }
          }
        }
      }
    }
    await _player.play(source: 'media session');
  }

  @override
  Future<void> pause() async => _player.pause(source: 'media session');

  @override
  Future<void> stop() async => _player.pause(source: 'media session stop');

  @override
  Future<void> onTaskRemoved() async {
    await pause();
    await super.onTaskRemoved();
  }

  @override
  Future<void> skipToNext() async => _player.next();

  @override
  Future<void> skipToPrevious() async => _player.previous();

  @override
  Future<void> seek(Duration position) async {
    playbackState.add(
      playbackState.value.copyWith(
        updatePosition: position,
        bufferedPosition: position,
      ),
    );
    await _player.seek(position);
  }

  /// A track chosen from the queue the media session publishes.
  ///
  /// A car on Bluetooth can resume by choosing the current track from its Now
  /// Playing list rather than pressing play. That always started the track
  /// over, so the current track resumes where it is instead, as a resumption
  /// item does in [playFromMediaId].
  @override
  Future<void> skipToQueueItem(int index) async {
    await _waitForPlayerRestore();
    final state = _container.read(playerProvider);
    if (index == state.queueIndex && state.currentSong != null) {
      PlaybackTrace.record(
        'queue item ${index + 1} chosen: already current, resuming',
      );
      await play();
      return;
    }
    PlaybackTrace.record('queue item ${index + 1} chosen: playing it');
    await _player.playTrackAt(index);
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    final shouldShuffle =
        shuffleMode == AudioServiceShuffleMode.all ||
        shuffleMode == AudioServiceShuffleMode.group;
    if (_container.read(playerProvider).shuffle != shouldShuffle) {
      _player.toggleShuffle();
    }
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    final targetMode = switch (repeatMode) {
      AudioServiceRepeatMode.one => RepeatMode.one,
      AudioServiceRepeatMode.all ||
      AudioServiceRepeatMode.group => RepeatMode.all,
      _ => RepeatMode.off,
    };
    _player.setRepeatMode(targetMode);
  }

  @override
  Future<dynamic> customAction(
    String name, [
    Map<String, dynamic>? extras,
  ]) async {
    if (name == _actionToggleFavorite) {
      await _player.toggleCurrentSongStarred();
      return true;
    } else if (name == _actionToggleShuffle) {
      _player.toggleShuffle();
      return true;
    }
    return super.customAction(name, extras);
  }

  // ── Converters ─────────────────────────────────────────────────────────────

  static String? _formatAudioQuality(Song song) {
    final format = (song.suffix ?? song.contentType?.split('/').last ?? '')
        .toUpperCase();
    if (format.isEmpty) return null;

    if (format == 'FLAC' || format == 'ALAC' || format == 'WAV') {
      if (song.sampleRate != null && song.sampleRate! > 0) {
        final kHz = (song.sampleRate! / 1000).toStringAsFixed(
          song.sampleRate! % 1000 == 0 ? 0 : 1,
        );
        if (song.bitDepth != null && song.bitDepth! > 0) {
          return '$format ${song.bitDepth}/$kHz';
        }
        return '$format ${kHz}kHz';
      }
      return '$format Lossless';
    }
    if (song.bitRate != null && song.bitRate! > 0) {
      return '$format ${song.bitRate}k';
    }
    return format;
  }

  static MediaItem songToMediaItem(
    Song song, {
    String? coverArtUrl,
    bool forNowPlaying = false,
  }) {
    final quality = forNowPlaying ? _formatAudioQuality(song) : null;

    final subtitleParts = <String>[
      if (song.artistName != null && song.artistName!.isNotEmpty)
        song.artistName!,
      if (song.albumName != null && song.albumName!.isNotEmpty) song.albumName!,
      if (quality != null && quality.isNotEmpty) quality,
    ];
    final subtitle = subtitleParts.isNotEmpty
        ? subtitleParts.join(' · ')
        : null;

    final fullTitle =
        (!forNowPlaying &&
            song.artistName != null &&
            song.artistName!.isNotEmpty)
        ? '${song.title} · ${song.artistName}'
        : song.title;

    return MediaItem(
      id: 'song_${song.id}',
      album: song.albumName ?? '',
      title: fullTitle,
      artist: song.artistName ?? '',
      displayTitle: fullTitle,
      displaySubtitle: subtitle,
      duration: Duration(seconds: song.duration),
      artUri: coverArtUrl != null ? Uri.tryParse(coverArtUrl) : null,
      playable: true,
      rating: song.starred
          ? const Rating.newHeartRating(true)
          : const Rating.newHeartRating(false),
      extras: {
        'songId': song.id,
        'serverId': song.serverId,
        'albumId': song.albumId,
        'artistId': song.artistId,
        'track': song.track,
        'starred': song.starred,
      },
    );
  }

  /// The media session's queue entry for [song], described with exactly the
  /// title, artist and album the Now Playing item carries.
  ///
  /// Android's Bluetooth stack (AVRCP) checks the active queue entry against
  /// the Now Playing metadata before it tells a car the track changed, and
  /// holds the update back while they differ. Head units that browse the now
  /// playing list also read these entries rather than the metadata. Entries
  /// used to read "Title · Artist" over "Artist · Album", which never matched:
  /// a car on Bluetooth alone was left showing the first track.
  static MediaItem songToQueueItem(Song song, {String? coverArtUrl}) {
    final item = songToMediaItem(song, coverArtUrl: coverArtUrl);
    return item.copyWith(
      title: song.title,
      displayTitle: song.title,
      displaySubtitle: item.artist,
      displayDescription: item.album,
    );
  }

  /// Media session metadata keys for a track's place in its list, which
  /// audio_service passes through from [MediaItem.extras].
  static const _trackNumberKey = 'android.media.metadata.TRACK_NUMBER';
  static const _numTracksKey = 'android.media.metadata.NUM_TRACKS';

  /// [item] marked as entry [index] of a queue [count] long.
  ///
  /// Bluetooth (AVRCP) sends a car the current track's number and the total,
  /// and Android falls back to "1 of 1" when the metadata has neither. Cars
  /// that mark the playing row of the now playing list by that number kept the
  /// first row checked whatever was playing. Android numbers the list's rows
  /// by queue position, so this does too, on the Now Playing item and on each
  /// queue entry alike — the two still have to match (see [songToQueueItem]).
  static MediaItem withQueuePosition(MediaItem item, int index, int count) =>
      item.copyWith(
        extras: {
          ...?item.extras,
          _trackNumberKey: index + 1,
          _numTracksKey: count,
        },
      );

  /// The `index + 1` of `count` that [withQueuePosition] put on [item].
  static (Object?, Object?) _queuePositionOf(MediaItem? item) =>
      (item?.extras?[_trackNumberKey], item?.extras?[_numTracksKey]);

  /// The media session queue for [songs], each entry numbered by its place.
  static List<MediaItem> songsToQueue(
    List<Song> songs, {
    String? coverArtUrl,
  }) => [
    for (final (i, s) in songs.indexed)
      withQueuePosition(
        songToQueueItem(s, coverArtUrl: coverArtUrl),
        i,
        songs.length,
      ),
  ];

  static MediaItem albumToMediaItem(Album album, SubsonicClient client) {
    final coverUrl = album.coverArtId != null
        ? client.getCoverArtUri(album.coverArtId!, size: 400).toString()
        : null;

    final subtitleParts = <String>[
      if (album.artistName != null && album.artistName!.isNotEmpty)
        album.artistName!,
      if (album.year != null) '${album.year}',
    ];
    final subtitle = subtitleParts.isNotEmpty
        ? subtitleParts.join(' · ')
        : null;

    return MediaItem(
      id: 'album_${album.id}',
      album: album.name,
      title: album.name,
      artist: album.artistName ?? '',
      displayTitle: album.name,
      displaySubtitle: subtitle,
      artUri: coverUrl != null ? Uri.tryParse(coverUrl) : null,
      playable: false,
      extras: {
        'albumId': album.id,
        'songCount': album.songCount,
        'year': album.year,
        AndroidContentStyle.browsableHintKey:
            AndroidContentStyle.listItemHintValue,
      },
    );
  }

  static MediaItem artistToMediaItem(Artist artist, SubsonicClient client) {
    final coverUrl = artist.coverArtId != null
        ? client.getCoverArtUri(artist.coverArtId!, size: 400).toString()
        : artist.imageUrl;

    final subtitle = artist.albumCount > 0
        ? '${artist.albumCount} ${artist.albumCount == 1 ? 'album' : 'albums'}'
        : null;

    return MediaItem(
      id: 'artist_${artist.id}',
      title: artist.name,
      artist: artist.name,
      displayTitle: artist.name,
      displaySubtitle: subtitle,
      artUri: coverUrl != null ? Uri.tryParse(coverUrl) : null,
      playable: false,
      extras: {
        'artistId': artist.id,
        'albumCount': artist.albumCount,
        AndroidContentStyle.browsableHintKey:
            AndroidContentStyle.gridItemHintValue,
      },
    );
  }

  static MediaItem playlistToMediaItem(
    Playlist playlist, [
    SubsonicClient? client,
  ]) {
    final coverUrl = playlist.coverArtId != null && client != null
        ? client.getCoverArtUri(playlist.coverArtId!, size: 400).toString()
        : null;

    return MediaItem(
      id: 'playlist_${playlist.id}',
      title: playlist.name,
      displayTitle: playlist.name,
      displaySubtitle: '${playlist.songCount} songs',
      artUri: coverUrl != null ? Uri.tryParse(coverUrl) : null,
      playable: false,
      extras: {
        'playlistId': playlist.id,
        'songCount': playlist.songCount,
        'duration': playlist.duration,
        AndroidContentStyle.browsableHintKey:
            AndroidContentStyle.listItemHintValue,
      },
    );
  }
}
