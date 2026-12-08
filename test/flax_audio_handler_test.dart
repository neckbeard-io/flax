import 'package:audio_service/audio_service.dart';
import 'package:file/file.dart';
import 'package:file/local.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/mockito.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flax/core/providers/library_provider.dart';
import 'package:flax/core/providers/offline_mode_provider.dart';
import 'package:flax/core/providers/server_provider.dart';
import 'package:flax/domain/enums.dart';
import 'package:flax/domain/models/models.dart';
import 'package:flax/domain/repositories/library_repository.dart';
import 'package:flax/features/player/player_provider.dart';
import 'package:flax/features/settings/android_auto_settings.dart';
import 'package:flax/services/audio/flax_audio_handler.dart';
import 'package:flax/services/audio/media_session_art.dart';
import 'package:flax/services/platform/car_connection_service.dart';
import 'package:flax/services/subsonic/subsonic_client.dart';
import 'package:flax/shared/widgets/cover_art_cache.dart';
import 'package:flax/shared/widgets/cover_index.dart';

import 'helpers/fake_cache_info_repository.dart';
import 'helpers/fake_cover_store.dart';

class MockLibraryRepository extends Mock implements LibraryRepository {
  @override
  Stream<List<Album>> watchAlbumList(AlbumListQuery? query) {
    return Stream.value([
      const Album(
        id: 'alb_1',
        serverId: 'srv_1',
        name: 'Random Access Memories',
        artistName: 'Daft Punk',
        coverArtId: 'art_1',
        songCount: 13,
        year: 2013,
      ),
    ]);
  }

  List<Artist>? artistsOverride;

  @override
  Future<void> syncAnnotations({bool force = false}) async {}

  @override
  Future<void> refreshArtist(String? artistId, {bool force = false}) async {}

  @override
  Future<void> refreshAlbum(String? albumId, {bool force = false}) async {}

  @override
  Future<void> refreshAlbumList(
    AlbumListQuery? query, {
    bool force = false,
  }) async {}

  @override
  Stream<List<Artist>> watchArtists() {
    return Stream.value(
      artistsOverride ??
          const [
            Artist(
              id: 'art_1',
              serverId: 'srv_1',
              name: 'Daft Punk',
              albumCount: 4,
              coverArtId: 'art_cover_1',
            ),
          ],
    );
  }

  @override
  Stream<List<Album>> watchArtistAlbums(String? artistId) {
    return Stream.value([
      const Album(
        id: 'alb_1',
        serverId: 'srv_1',
        name: 'Random Access Memories',
        artistName: 'Daft Punk',
        coverArtId: 'art_1',
      ),
    ]);
  }

  @override
  Stream<List<Song>> watchAlbumSongs(String? albumId) {
    return Stream.value([
      const Song(
        id: 'song_1',
        serverId: 'srv_1',
        title: 'Get Lucky',
        artistName: 'Daft Punk',
        albumName: 'Random Access Memories',
        duration: 248,
        coverArtId: 'art_1',
        starred: true,
      ),
    ]);
  }

  @override
  Stream<Song?> watchSong(String? songId) {
    return Stream.value(
      const Song(
        id: 'song_1',
        serverId: 'srv_1',
        title: 'Get Lucky',
        artistName: 'Daft Punk',
        albumName: 'Random Access Memories',
        duration: 248,
        coverArtId: 'art_1',
        starred: true,
      ),
    );
  }

  @override
  Stream<Album?> watchAlbum(String? albumId) {
    return Stream.value(
      const Album(
        id: 'alb_1',
        serverId: 'srv_1',
        name: 'Random Access Memories',
        artistName: 'Daft Punk',
      ),
    );
  }

  @override
  Stream<Artist?> watchArtist(String? artistId) {
    return Stream.value(
      const Artist(id: 'art_1', serverId: 'srv_1', name: 'Daft Punk'),
    );
  }

  @override
  Future<List<Song>> getDownloadedSongs() async {
    return [
      const Song(
        id: 'song_cached_1',
        serverId: 'srv_1',
        title: 'Instant Crush',
        artistName: 'Daft Punk',
        albumName: 'Random Access Memories',
        duration: 337,
      ),
    ];
  }

  @override
  Stream<List<Song>> watchSongSearch(String? query, {int limit = 20}) {
    return Stream.value([
      const Song(
        id: 'song_1',
        serverId: 'srv_1',
        title: 'Get Lucky',
        artistName: 'Daft Punk',
        albumName: 'Random Access Memories',
        duration: 248,
      ),
    ]);
  }

  @override
  Stream<List<Album>> watchAlbumSearch(String? query, {int limit = 20}) {
    return Stream.value([
      const Album(
        id: 'alb_1',
        serverId: 'srv_1',
        name: 'Random Access Memories',
        artistName: 'Daft Punk',
      ),
    ]);
  }

  @override
  Stream<List<Album>> watchDownloadedAlbums({AlbumListQuery? query}) {
    return Stream.value([
      const Album(
        id: 'alb_1',
        serverId: 'srv_1',
        name: 'Random Access Memories',
        artistName: 'Daft Punk',
      ),
    ]);
  }

  @override
  Stream<List<Artist>> watchDownloadedArtists() {
    return Stream.value(
      artistsOverride ??
          const [
            Artist(
              id: 'art_1',
              serverId: 'srv_1',
              name: 'Daft Punk',
              albumCount: 4,
              coverArtId: 'art_cover_1',
            ),
          ],
    );
  }

  @override
  Stream<List<Album>> watchDownloadedArtistAlbums(String? artistId) {
    return Stream.value([
      const Album(
        id: 'alb_1',
        serverId: 'srv_1',
        name: 'Random Access Memories',
        artistName: 'Daft Punk',
        coverArtId: 'art_1',
      ),
    ]);
  }

  @override
  Stream<List<Song>> watchDownloadedAlbumSongs(String? albumId) {
    return Stream.value([
      const Song(
        id: 'song_1',
        serverId: 'srv_1',
        title: 'Get Lucky',
        artistName: 'Daft Punk',
        albumName: 'Random Access Memories',
        duration: 248,
        coverArtId: 'art_1',
        starred: true,
      ),
    ]);
  }

  @override
  Stream<List<Song>> watchDownloadedSongSearch(
    String? query, {
    int limit = 20,
  }) {
    return Stream.value([
      const Song(
        id: 'song_cached_1',
        serverId: 'srv_1',
        title: 'Instant Crush',
        artistName: 'Daft Punk',
        albumName: 'Random Access Memories',
        duration: 337,
      ),
    ]);
  }
}

class MockSubsonicClient extends Mock implements SubsonicClient {
  @override
  Future<void> whenTargetChosen() async {}

  @override
  Future<String?> tryPing({Duration? timeout}) async => null;

  @override
  Uri getCoverArtUri(String? id, {int? size}) {
    return Uri.parse(
      'https://music.example.com/rest/getCoverArt?id=$id&size=$size',
    );
  }

  @override
  Future<SearchResult> getStarred() async {
    return const SearchResult();
  }

  @override
  Future<List<Album>> getAlbumList(
    AlbumListType? type, {
    int? count,
    int? offset,
    String? genre,
    int? fromYear,
    int? toYear,
  }) async {
    return [
      const Album(
        id: 'alb_1',
        serverId: 'srv_1',
        name: 'Random Access Memories',
        artistName: 'Daft Punk',
        coverArtId: 'art_1',
      ),
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;
  late MockLibraryRepository mockRepo;
  late MockSubsonicClient mockClient;
  late FlaxAudioHandler handler;
  late Directory coverDir;
  late FakeCoverStore covers;

  setUp(() {
    // Providers that load their own preferences would otherwise fail on a
    // missing plugin, surfacing as an async error in whichever test runs next.
    SharedPreferences.setMockInitialValues({});
    mockRepo = MockLibraryRepository();
    mockClient = MockSubsonicClient();
    coverDir = const LocalFileSystem().systemTempDirectory.createTempSync(
      'flax_handler_covers_',
    );
    covers = FakeCoverStore(coverDir);
    CoverArtCache.resetForTest();

    container = ProviderContainer(
      overrides: [
        artCacheProvider.overrideWithValue(covers),
        coverIndexReaderProvider.overrideWithValue(
          () => CoverIndex.read(
            repo: FakeCacheInfoRepository(),
            directory: coverDir,
          ),
        ),
        libraryRepositoryProvider.overrideWithValue(mockRepo),
        subsonicClientProvider.overrideWithValue(mockClient),
        activeServerProvider.overrideWithValue(
          const Server(
            id: 'srv_1',
            name: 'Home Server',
            url: 'https://music.example.com',
            username: 'driver',
            tokenHash: 'tok',
            salt: 'salt',
          ),
        ),
      ],
    );

    handler = FlaxAudioHandler(container);
  });

  tearDown(() {
    container.dispose();
    coverDir.deleteSync(recursive: true);
  });

  group('FlaxAudioHandler Android Auto Browse Tree', () {
    test('the root is the default four tabs, with no mode toggle', () async {
      final root = await handler.getChildren(AudioService.browsableRootId);
      expect(root.map((e) => e.id), [
        FlaxAudioHandler.kRecentNode,
        FlaxAudioHandler.kArtistsNode,
        FlaxAudioHandler.kAlbumsNode,
        FlaxAudioHandler.kPlaylistsNode,
      ]);
      expect(root.first.title, equals('Recently Added'));
      // Android Auto shows only browsable root items as tabs.
      expect(root.every((e) => e.playable == false), isTrue);
    });

    test('the root tabs use the monochrome tab icons', () async {
      await container
          .read(androidAutoTabsProvider.notifier)
          .setSelected(AutoTab.playlists, false);
      await container
          .read(androidAutoTabsProvider.notifier)
          .setSelected(AutoTab.favorites, true);

      final root = await handler.getChildren(AudioService.browsableRootId);
      expect(root.map((e) => e.artUri.toString()), [
        'android.resource://com.flaxplayer.flax/drawable/ic_tab_recently_added',
        'android.resource://com.flaxplayer.flax/drawable/ic_tab_artists',
        'android.resource://com.flaxplayer.flax/drawable/ic_tab_albums',
        'android.resource://com.flaxplayer.flax/drawable/ic_tab_favorites',
      ]);
    });

    test('the root follows the chosen tabs, in their fixed order', () async {
      final tabs = container.read(androidAutoTabsProvider.notifier);
      await tabs.setSelected(AutoTab.recentlyAdded, false);
      await tabs.setSelected(AutoTab.albums, false);
      await tabs.setSelected(AutoTab.favorites, true);

      final root = await handler.getChildren(AudioService.browsableRootId);
      expect(root.map((e) => e.id), [
        FlaxAudioHandler.kArtistsNode,
        FlaxAudioHandler.kPlaylistsNode,
        FlaxAudioHandler.kFavoritesNode,
      ]);
    });

    test('the root never has more than four tabs', () async {
      SharedPreferences.setMockInitialValues({
        AndroidAutoTabsNotifier.storageKey: [
          for (final tab in AutoTab.values) tab.name,
        ],
      });
      final fresh = ProviderContainer(
        overrides: [
          artCacheProvider.overrideWithValue(covers),
          coverIndexReaderProvider.overrideWithValue(
            () async => throw StateError('no index'),
          ),
          libraryRepositoryProvider.overrideWithValue(mockRepo),
          subsonicClientProvider.overrideWithValue(mockClient),
        ],
      );
      addTearDown(fresh.dispose);

      final root = await FlaxAudioHandler(
        fresh,
      ).getChildren(AudioService.browsableRootId);
      expect(root, hasLength(4));
      expect(
        root.map((e) => e.id),
        isNot(contains(FlaxAudioHandler.kFavoritesNode)),
      );
    });

    test('the first browse waits for the saved tabs', () async {
      // What a headless start looks like: the car browses the root the moment
      // the handler exists, before the saved choice has been read.
      SharedPreferences.setMockInitialValues({
        AndroidAutoTabsNotifier.storageKey: ['favorites', 'artists'],
      });
      final fresh = ProviderContainer(
        overrides: [
          artCacheProvider.overrideWithValue(covers),
          coverIndexReaderProvider.overrideWithValue(
            () async => throw StateError('no index'),
          ),
          libraryRepositoryProvider.overrideWithValue(mockRepo),
          subsonicClientProvider.overrideWithValue(mockClient),
        ],
      );
      addTearDown(fresh.dispose);

      final root = await FlaxAudioHandler(
        fresh,
      ).getChildren(AudioService.browsableRootId);
      expect(root.map((e) => e.id), [
        FlaxAudioHandler.kArtistsNode,
        FlaxAudioHandler.kFavoritesNode,
      ]);
    });

    test('choosing tabs on the phone refreshes the car', () async {
      var refreshes = 0;
      final sub = handler
          .subscribeToChildren(AudioService.browsableRootId)
          .listen((_) => refreshes++);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      final baseline = refreshes;

      await container
          .read(androidAutoTabsProvider.notifier)
          .setSelected(AutoTab.playlists, false);
      await pumpEventQueue();
      expect(refreshes, greaterThan(baseline));
    });

    test('the old mode toggle id no longer switches offline mode', () async {
      await handler.playFromMediaId('toggle_offline_mode');
      expect(container.read(offlineManualOverrideProvider), isFalse);
    });

    test('fetches recently added albums', () async {
      final recentSection = await handler.getChildren(
        'albums_section_recentlyAdded',
      );
      expect(recentSection.length, equals(1));
      expect(recentSection.first.title, equals('Random Access Memories'));
    });

    test('returns standard sections under albums node', () async {
      final sections = await handler.getChildren(FlaxAudioHandler.kAlbumsNode);
      expect(sections.length, equals(8));
      expect(
        sections.map((s) => s.id),
        containsAll([
          'albums_section_all',
          'albums_section_recentlyAdded',
          'albums_section_recentlyPlayed',
          'albums_section_random',
          'albums_section_mostPlayed',
          'albums_section_favorites',
          'albums_section_topRated',
          'albums_section_downloaded',
        ]),
      );
      expect(sections.first.title, equals('All'));

      final albums = await handler.getChildren('albums_section_recentlyAdded');
      expect(albums.length, equals(1));
      expect(albums.first.id, equals('album_alb_1'));
      expect(albums.first.title, equals('Random Access Memories'));
    });

    test('fetches artists list', () async {
      final artists = await handler.getChildren(FlaxAudioHandler.kArtistsNode);
      expect(artists.length, equals(1));
      expect(artists.first.id, equals('artist_art_1'));
      expect(artists.first.title, equals('Daft Punk'));
    });

    test('groups artists by A-Z letter index when count exceeds 60', () async {
      mockRepo.artistsOverride = List.generate(
        70,
        (i) => Artist(
          id: 'art_$i',
          serverId: 'srv_1',
          name: i < 35 ? 'Artist A$i' : 'Band B$i',
          albumCount: 1,
          starred: i == 0,
        ),
      );

      final categories = await handler.getChildren(
        FlaxAudioHandler.kArtistsNode,
      );
      expect(categories.length, equals(3));
      expect(categories[0].id, equals('artists_starred'));
      expect(categories[1].id, equals('artists_letter_A'));
      expect(categories[2].id, equals('artists_letter_B'));

      final letterA = await handler.getChildren('artists_letter_A');
      expect(letterA.length, equals(35));
      expect(letterA.first.title, equals('Artist A0'));
    });

    test('fetches albums by artist', () async {
      final albums = await handler.getChildren('artist_art_1');
      expect(albums.length, equals(1));
      expect(albums.first.id, equals('album_alb_1'));
      expect(albums.first.title, equals('Random Access Memories'));
    });

    test('fetches album tracks', () async {
      final tracks = await handler.getChildren('album_alb_1');
      expect(tracks.length, equals(1));
      expect(tracks.first.id, equals('song_song_1'));
      expect(tracks.first.title, equals('Get Lucky · Daft Punk'));
      expect(tracks.first.artist, equals('Daft Punk'));
    });

    test(
      'filters browse tree into downloaded views when offline mode is active',
      () async {
        container.read(offlineManualOverrideProvider.notifier).set(true);

        final root = await handler.getChildren(AudioService.browsableRootId);
        final artistsTab = root.firstWhere(
          (e) => e.id == FlaxAudioHandler.kArtistsNode,
        );
        expect(artistsTab.displaySubtitle, equals('Downloaded artists'));

        final albums = await handler.getChildren(FlaxAudioHandler.kAlbumsNode);
        expect(
          albums.map((s) => s.id),
          containsAll([
            'albums_section_all',
            'albums_section_recentlyAdded',
            'albums_section_favorites',
          ]),
        );

        final artists = await handler.getChildren(
          FlaxAudioHandler.kArtistsNode,
        );
        expect(artists.length, equals(1));
        expect(artists.first.title, equals('Daft Punk'));

        final recent = await handler.getChildren(FlaxAudioHandler.kRecentNode);
        expect(recent.length, equals(1));
        expect(recent.first.title, equals('Random Access Memories'));
      },
    );

    test('auto-offline on Android Auto setting filters browse tree', () async {
      container.read(offlineOnAndroidAutoSettingProvider.notifier).set(true);

      final root = await handler.getChildren(AudioService.browsableRootId);
      final artistsTab = root.firstWhere(
        (e) => e.id == FlaxAudioHandler.kArtistsNode,
      );
      expect(artistsTab.displaySubtitle, equals('Downloaded artists'));

      final tracks = await handler.getChildren('album_alb_1');
      expect(tracks.first.title, equals('Get Lucky · Daft Punk'));
    });
  });

  group('FlaxAudioHandler getMediaItem', () {
    test('retrieves song media item by id', () async {
      final item = await handler.getMediaItem('song_song_1');
      expect(item, isNotNull);
      expect(item!.id, equals('song_song_1'));
      expect(item.title, equals('Get Lucky · Daft Punk'));
      expect(item.artist, equals('Daft Punk'));
      expect(item.rating?.hasHeart(), isTrue);
    });

    test('retrieves album media item by id', () async {
      final item = await handler.getMediaItem('album_alb_1');
      expect(item, isNotNull);
      expect(item!.id, equals('album_alb_1'));
      expect(item.title, equals('Random Access Memories'));
    });
  });

  group('FlaxAudioHandler Model Converters', () {
    test('converts Song to MediaItem with heart rating', () {
      const song = Song(
        id: 's123',
        serverId: 'srv_1',
        title: 'Starboy',
        artistName: 'The Weeknd',
        albumName: 'Starboy',
        duration: 230,
        starred: true,
      );

      final item = FlaxAudioHandler.songToMediaItem(
        song,
        coverArtUrl: 'https://example.com/art.jpg',
      );

      expect(item.id, equals('song_s123'));
      expect(item.title, equals('Starboy · The Weeknd'));
      expect(item.displayTitle, equals('Starboy · The Weeknd'));
      expect(item.artist, equals('The Weeknd'));
      expect(item.album, equals('Starboy'));
      expect(item.duration, equals(const Duration(seconds: 230)));
      expect(item.artUri, equals(Uri.parse('https://example.com/art.jpg')));
      expect(item.rating?.hasHeart(), isTrue);
      expect(item.playable, isTrue);

      final nowPlayingItem = FlaxAudioHandler.songToMediaItem(
        song,
        coverArtUrl: 'https://example.com/art.jpg',
        forNowPlaying: true,
      );
      expect(nowPlayingItem.title, equals('Starboy'));
      expect(nowPlayingItem.displayTitle, equals('Starboy'));
    });

    // Android's Bluetooth stack holds a track change back until the active
    // queue entry describes the same song as the Now Playing metadata: the
    // entry's title, subtitle and description against its title, artist and
    // album. A car on Bluetooth alone kept showing the first track.
    test('describes a queue entry as the Now Playing item', () {
      const song = Song(
        id: 's123',
        serverId: 'srv_1',
        title: 'Starboy',
        artistName: 'The Weeknd',
        albumName: 'Starboy',
        duration: 230,
        suffix: 'flac',
        bitRate: 1000,
      );

      final nowPlaying = FlaxAudioHandler.songToMediaItem(
        song,
        forNowPlaying: true,
      );
      final entry = FlaxAudioHandler.songToQueueItem(song);

      expect(entry.id, nowPlaying.id);
      expect(entry.title, nowPlaying.title);
      expect(entry.displayTitle, nowPlaying.title);
      expect(entry.displaySubtitle, nowPlaying.artist);
      expect(entry.displayDescription, nowPlaying.album);
    });

    test('describes a queue entry with no artist or album', () {
      const song = Song(id: 's9', serverId: 'srv_1', title: 'Untitled');

      final nowPlaying = FlaxAudioHandler.songToMediaItem(
        song,
        forNowPlaying: true,
      );
      final entry = FlaxAudioHandler.songToQueueItem(song);

      expect(entry.displaySubtitle, nowPlaying.artist);
      expect(entry.displayDescription, nowPlaying.album);
    });
  });

  group('FlaxAudioHandler State Updates', () {
    // Bluetooth sends a car the playing track's number, and Android reports
    // "1 of 1" when the metadata has none: a car that checks the playing row
    // of its now playing list by that number kept the first row checked.
    test('numbers the Now Playing item and queue by queue position', () {
      const songs = [
        Song(id: 'a', serverId: 'srv_1', title: 'One', artistName: 'X'),
        Song(id: 'b', serverId: 'srv_1', title: 'Two', artistName: 'X'),
        Song(id: 'c', serverId: 'srv_1', title: 'Three', artistName: 'X'),
      ];
      const trackNumber = 'android.media.metadata.TRACK_NUMBER';
      const numTracks = 'android.media.metadata.NUM_TRACKS';

      handler.updateFromPlayerState(
        PlayerState(currentSong: songs[1], queue: songs, queueIndex: 1),
      );
      expect(handler.mediaItem.value!.extras![trackNumber], 2);
      expect(handler.mediaItem.value!.extras![numTracks], 3);
      expect(
        [for (final e in handler.queue.value) e.extras![trackNumber]],
        [1, 2, 3],
      );
      expect(
        [for (final e in handler.queue.value) e.extras![numTracks]],
        [3, 3, 3],
      );

      handler.updateFromPlayerState(
        PlayerState(currentSong: songs[2], queue: songs, queueIndex: 2),
      );
      expect(handler.mediaItem.value!.title, 'Three');
      expect(handler.mediaItem.value!.extras![trackNumber], 3);
      expect(handler.playbackState.value.queueIndex, 2);
    });

    test('renumbers the Now Playing item when its song moves', () {
      const a = Song(id: 'a', serverId: 'srv_1', title: 'One');
      const b = Song(id: 'b', serverId: 'srv_1', title: 'Two');
      const trackNumber = 'android.media.metadata.TRACK_NUMBER';

      handler.updateFromPlayerState(
        const PlayerState(currentSong: a, queue: [a, b], queueIndex: 0),
      );
      expect(handler.mediaItem.value!.extras![trackNumber], 1);

      handler.updateFromPlayerState(
        const PlayerState(currentSong: a, queue: [b, a], queueIndex: 1),
      );
      expect(handler.mediaItem.value!.extras![trackNumber], 2);
      expect(handler.queue.value[1].extras![trackNumber], 2);
    });

    test('updates playbackState, mediaItem, and queue from PlayerState', () {
      const currentSong = Song(
        id: 'song_active',
        serverId: 'srv_1',
        title: 'Harder, Better, Faster, Stronger',
        artistName: 'Daft Punk',
        albumName: 'Discovery',
        duration: 224,
      );

      final state = PlayerState(
        currentSong: currentSong,
        queue: const [currentSong],
        queueIndex: 0,
        isPlaying: true,
        position: const Duration(seconds: 45),
        duration: const Duration(seconds: 224),
      );

      handler.updateFromPlayerState(state);

      expect(handler.mediaItem.value, isNotNull);
      expect(
        handler.mediaItem.value!.title,
        equals('Harder, Better, Faster, Stronger'),
      );
      expect(handler.queue.value.length, equals(1));
      expect(
        handler.queue.value.first.title,
        equals('Harder, Better, Faster, Stronger'),
      );
      expect(
        handler.queue.value.first.displaySubtitle,
        handler.mediaItem.value!.artist,
      );
      expect(
        handler.queue.value.first.displayDescription,
        handler.mediaItem.value!.album,
      );
      expect(handler.playbackState.value.playing, isTrue);
      expect(
        handler.playbackState.value.updatePosition,
        equals(const Duration(seconds: 45)),
      );
      expect(
        handler.playbackState.value.controls.any(
          (c) => c.customAction?.name == 'toggleFavorite',
        ),
        isTrue,
      );
      expect(
        handler.playbackState.value.systemActions.contains(MediaAction.prepare),
        isTrue,
      );
      expect(
        handler.playbackState.value.systemActions.contains(
          MediaAction.playFromMediaId,
        ),
        isTrue,
      );
      expect(
        handler.playbackState.value.systemActions.contains(
          MediaAction.skipToQueueItem,
        ),
        isTrue,
      );
    });

    test(
      'prepare() activates fallback media and sets state to ready',
      () async {
        expect(handler.mediaItem.value, isNull);

        await handler.prepare();

        expect(handler.mediaItem.value, isNotNull);
        expect(handler.mediaItem.value!.id, equals('song_song_1'));
        expect(
          handler.playbackState.value.processingState,
          equals(AudioProcessingState.ready),
        );
        expect(handler.playbackState.value.playing, isFalse);
      },
    );

    test(
      'prepareFromMediaId() loads song and sets state to ready without playing',
      () async {
        await handler.prepareFromMediaId('song_song_1');

        expect(handler.mediaItem.value, isNotNull);
        expect(handler.mediaItem.value!.id, equals('song_song_1'));
        expect(handler.mediaItem.value!.title, equals('Get Lucky'));
        expect(
          handler.playbackState.value.processingState,
          equals(AudioProcessingState.ready),
        );
        expect(handler.playbackState.value.playing, isFalse);
      },
    );

    test(
      'subscribeToChildren emits when notifyChildrenChanged is called',
      () async {
        final stream = handler.subscribeToChildren(
          FlaxAudioHandler.kRecentNode,
        );
        expect(stream, isNotNull);

        var eventCount = 0;
        final sub = stream.listen((_) {
          eventCount++;
        });

        handler.notifyChildrenChanged(FlaxAudioHandler.kRecentNode);
        await pumpEventQueue();

        expect(eventCount, greaterThanOrEqualTo(1));
        await sub.cancel();
      },
    );

    test('returns root categories even if client or library is null', () async {
      final emptyContainer = ProviderContainer(
        overrides: [
          artCacheProvider.overrideWithValue(covers),
          coverIndexReaderProvider.overrideWithValue(
            () async => throw StateError('no index'),
          ),
          libraryRepositoryProvider.overrideWithValue(null),
          subsonicClientProvider.overrideWithValue(null),
        ],
      );
      addTearDown(emptyContainer.dispose);

      final uninitializedHandler = FlaxAudioHandler(emptyContainer);
      final root = await uninitializedHandler.getChildren(
        AudioService.browsableRootId,
      );
      expect(root.length, equals(4));
      expect(root.first.id, equals(FlaxAudioHandler.kRecentNode));
    });
  });

  group('Android Auto art, resumption and refreshes', () {
    const song = Song(
      id: 'song_art',
      serverId: 'srv_1',
      title: 'Veridis Quo',
      artistName: 'Daft Punk',
      coverArtId: 'art_9',
      duration: 345,
    );

    test('Now Playing art comes from the cover on disk', () async {
      // This cover is already stored at full size. The car's Now Playing panel
      // used to be given a fresh server URL instead, so it sat black until a
      // download finished — or for good, offline.
      final stored = covers.add(coverCacheKey('art_9', 768));

      handler.updateFromPlayerState(
        const PlayerState(currentSong: song, queue: [song]),
      );
      await pumpEventQueue();

      final art = handler.mediaItem.value!.artUri!;
      expect(art.scheme, 'file');
      expect(art.toFilePath(), stored.path);
      expect(covers.downloaded, isEmpty);
    });

    test(
      'on Android, the stored cover is shared through the provider',
      () async {
        // Android Auto opens this URI in its own process, where a file:// path
        // into flax's storage is unreadable: the large view (left) showed the
        // cover and the small card (right) stayed empty.
        final stored = covers.add(coverCacheKey('art_9', 768));
        final shared = Uri.parse(
          'content://$mediaSessionArtAuthority/${p.basename(stored.path)}',
        );

        // Found on disk after the track starts.
        final first = FlaxAudioHandler(container, android: true);
        first.updateFromPlayerState(
          const PlayerState(currentSong: song, queue: [song]),
        );
        await pumpEventQueue();
        expect(first.mediaItem.value!.artUri, shared);

        // Already known, so the track starts with it.
        final second = FlaxAudioHandler(container, android: true);
        second.updateFromPlayerState(
          const PlayerState(currentSong: song, queue: [song]),
        );
        expect(second.mediaItem.value!.artUri, shared);
      },
    );

    test(
      'on Android, an unstored cover is stored, never sent as a URL',
      () async {
        // A server URL in the session carries the login token to every media
        // controller, and the system logs it when it refuses to load it.
        final android = FlaxAudioHandler(container, android: true);
        android.updateFromPlayerState(
          const PlayerState(currentSong: song, queue: [song]),
        );
        expect(android.mediaItem.value!.artUri, isNull);

        await pumpEventQueue();

        expect(covers.downloaded, [coverCacheKey('art_9', 768)]);
        final art = android.mediaItem.value!.artUri!;
        expect(art.scheme, 'content');
        expect(
          art.pathSegments.single,
          p.basename(covers.files.values.single.path),
        );
      },
    );

    test('online, a thumbnail does not stand in for the full cover', () async {
      // The mini player stored this thumbnail when the track started. Taking
      // it as the Now Playing art drew it full-screen on the car's card.
      covers.add(coverCacheKey('art_9', 128));
      final android = FlaxAudioHandler(container, android: true);

      android.updateFromPlayerState(
        const PlayerState(currentSong: song, queue: [song]),
      );
      await pumpEventQueue();

      expect(covers.downloaded, [coverCacheKey('art_9', 768)]);
      expect(
        android.mediaItem.value!.artUri!.pathSegments.single,
        p.basename(covers.files[coverCacheKey('art_9', 768)]!.path),
      );
    });

    test('offline, the album cover replaces a track thumbnail', () async {
      // Offline nothing better can be fetched, but the library sync stored the
      // album's cover at the configured quality.
      const track = Song(
        id: 'song_ayam',
        serverId: 'srv_1',
        title: 'The Brook',
        albumId: 'alb_ayam',
        coverArtId: 'mf-brook',
      );
      covers.add(coverCacheKey('mf-brook', 128));
      final album = covers.add(coverCacheKey('al-ayam', 512));
      final offline = ProviderContainer(
        overrides: [
          coverIndexReaderProvider.overrideWithValue(
            () async => throw StateError('no index'),
          ),
          artCacheProvider.overrideWithValue(covers),
          libraryRepositoryProvider.overrideWithValue(
            _AlbumCoverRepo('al-ayam'),
          ),
          subsonicClientProvider.overrideWithValue(mockClient),
          offlineManualOverrideProvider.overrideWith(
            (ref) => OfflineManualNotifier(initialValue: true),
          ),
        ],
      );
      addTearDown(offline.dispose);
      final android = FlaxAudioHandler(offline, android: true);

      android.updateFromPlayerState(
        const PlayerState(currentSong: track, queue: [track]),
      );
      await pumpEventQueue();

      expect(covers.downloaded, isEmpty);
      expect(
        android.mediaItem.value!.artUri!.pathSegments.single,
        p.basename(album.path),
      );
    });

    test('offline with no stored cover, the server is not asked', () async {
      final offline = ProviderContainer(
        overrides: [
          coverIndexReaderProvider.overrideWithValue(
            () async => throw StateError('no index'),
          ),
          artCacheProvider.overrideWithValue(covers),
          libraryRepositoryProvider.overrideWithValue(mockRepo),
          subsonicClientProvider.overrideWithValue(mockClient),
          offlineManualOverrideProvider.overrideWith(
            (ref) => OfflineManualNotifier(initialValue: true),
          ),
        ],
      );
      addTearDown(offline.dispose);
      final offlineHandler = FlaxAudioHandler(offline);

      offlineHandler.updateFromPlayerState(
        const PlayerState(currentSong: song, queue: [song]),
      );
      await pumpEventQueue();

      expect(offlineHandler.mediaItem.value!.artUri, isNull);
    });

    test('the resumption root is not the Recently Added tab', () async {
      // audio_service asks "what should be resumed" through a root named
      // 'recent'. The tab used to share that id, so Android Auto was handed
      // the newest albums instead of the track to resume.
      expect(FlaxAudioHandler.kRecentNode, isNot(AudioService.recentRootId));
      final items = await handler.getChildren(AudioService.recentRootId);
      expect(items.where((i) => i.id.startsWith('album_')), isEmpty);
    });

    test(
      'the browse tree refreshes only when the offline mode changes',
      () async {
        var refreshes = 0;
        final sub = handler
            .subscribeToChildren(AudioService.browsableRootId)
            .listen((_) => refreshes++);
        addTearDown(sub.cancel);
        await pumpEventQueue();
        final baseline = refreshes;

        // A car connecting with auto-offline off changes nothing on screen.
        container.read(isCarConnectedProvider.notifier).setCarConnected(true);
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(refreshes, baseline);

        await container.read(offlineManualOverrideProvider.notifier).set(true);
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(refreshes, greaterThan(baseline));
      },
    );
  });

  group('FlaxAudioHandler queue item chosen', () {
    const songs = [
      Song(id: 'a', serverId: 'srv_1', title: 'One'),
      Song(id: 'b', serverId: 'srv_1', title: 'Two'),
      Song(id: 'c', serverId: 'srv_1', title: 'Three'),
    ];

    late _RecordingPlayer player;
    late ProviderContainer carContainer;
    late FlaxAudioHandler carHandler;

    setUp(() {
      player = _RecordingPlayer(
        PlayerState(
          currentSong: songs[1],
          queue: songs,
          queueIndex: 1,
          position: const Duration(seconds: 83),
        ),
      );
      carContainer = ProviderContainer(
        overrides: [
          libraryRepositoryProvider.overrideWithValue(mockRepo),
          subsonicClientProvider.overrideWithValue(mockClient),
          playerProvider.overrideWith((ref) => player),
        ],
      );
      carHandler = FlaxAudioHandler(carContainer);
    });

    tearDown(() => carContainer.dispose());

    // A car on Bluetooth can resume by choosing the playing row of its Now
    // Playing list. That restarted the track from the top.
    test('the current track resumes where it was', () async {
      await carHandler.skipToQueueItem(1);
      expect(player.plays, 1);
      expect(player.jumps, isEmpty);
    });

    test('another track plays from its start', () async {
      await carHandler.skipToQueueItem(2);
      expect(player.plays, 0);
      expect(player.jumps, [2]);
    });
  });
}

/// A library whose albums all carry [coverArtId].
class _AlbumCoverRepo extends MockLibraryRepository {
  _AlbumCoverRepo(this.coverArtId);

  final String coverArtId;

  @override
  Stream<Album?> watchAlbum(String? albumId) => Stream.value(
    Album(
      id: albumId ?? '',
      serverId: 'srv_1',
      name: 'Ayam',
      coverArtId: coverArtId,
    ),
  );
}

/// A player that records what the media session asked of it.
class _RecordingPlayer extends StateNotifier<PlayerState>
    implements PlayerNotifier {
  _RecordingPlayer(super.state);

  int plays = 0;
  final jumps = <int>[];

  @override
  Future<void> waitForRestore() async {}

  @override
  void notePlayRequested() {}

  @override
  Future<void> play({String source = 'app'}) async => plays++;

  @override
  Future<void> playTrackAt(int index) async => jumps.add(index);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
