import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flax/core/providers/library_provider.dart';
import 'package:flax/core/providers/server_provider.dart';
import 'package:flax/domain/enums.dart';
import 'package:flax/domain/models/models.dart';
import 'package:flax/domain/repositories/music_backend.dart';
import 'package:flax/services/cache/audio_cache_service.dart';
import 'package:flax/services/database/database.dart';
import 'package:flax/services/database/library_dao.dart';
import 'package:flax/services/library/library_repository_impl.dart';

const _sid = 'srv';

Song _song(String id, int track) => Song(
  id: id,
  serverId: _sid,
  albumId: 'al',
  artistId: 'ar',
  title: 'Song $id',
  track: track,
);

const _album = Album(
  id: 'al',
  serverId: _sid,
  name: 'Unia',
  artistId: 'ar',
  songCount: 3,
);

class _Backend implements MusicBackend {
  int albumFetches = 0;

  @override
  Future<Album> getAlbum(String id) async => _album;

  @override
  Future<List<Song>> getAlbumSongs(String albumId) async {
    albumFetches++;
    return [_song('s1', 1), _song('s2', 2), _song('s3', 3)];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

/// With no client, `cacheSong` stops at once, so these check what gets
/// queued: the track list a download works from.
void main() {
  late FlaxDatabase db;
  late LibraryDao dao;
  late _Backend backend;
  late ProviderContainer container;

  Future<Map<String, int>> states() async => {
    for (final row in await db.select(db.songs).get())
      row.id: row.downloadState,
  };

  final allQueued = {
    's1': DownloadState.queued.index,
    's2': DownloadState.queued.index,
    's3': DownloadState.queued.index,
  };

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = FlaxDatabase.memory();
    dao = LibraryDao(db);
    backend = _Backend();
    container = ProviderContainer(
      overrides: [
        libraryDaoProvider.overrideWithValue(dao),
        libraryRepositoryProvider.overrideWithValue(
          LibraryRepositoryImpl(dao, backend, _sid),
        ),
        subsonicClientProvider.overrideWithValue(null),
      ],
    );
    // The album is known, but only one of its tracks: as when a track turned
    // up in random songs or a search before its album was ever opened.
    await dao.upsertAlbums(const [_album], DateTime.utc(2026));
    await dao.upsertSongs([_song('s2', 2)], DateTime.utc(2026));
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  AudioCacheService service() => container.read(audioCacheServiceProvider);

  test('an album download fetches the tracks the library is missing', () async {
    await service().cacheAlbum('al');

    expect(backend.albumFetches, 1);
    expect(await states(), allQueued);
  });

  test('an artist download fetches each album\'s missing tracks', () async {
    await service().cacheArtist('ar');

    expect(backend.albumFetches, 1);
    expect(await states(), allQueued);
  });

  test('a complete album is downloaded without asking the server', () async {
    await dao.upsertSongs([_song('s1', 1), _song('s3', 3)], DateTime.utc(2026));

    await service().cacheAlbum('al');

    expect(backend.albumFetches, 0);
    expect(await states(), allQueued);
  });
}
