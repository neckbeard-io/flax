import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flax/core/providers/library_provider.dart';
import 'package:flax/core/providers/server_provider.dart';
import 'package:flax/core/tasks/task_registry.dart';
import 'package:flax/domain/enums.dart';
import 'package:flax/domain/models/models.dart';
import 'package:flax/domain/repositories/music_backend.dart';
import 'package:flax/l10n/app_localizations.dart';
import 'package:flax/services/cache/audio_cache_service.dart';
import 'package:flax/services/cache/storage_manager.dart';
import 'package:flax/services/database/database.dart';
import 'package:flax/services/database/library_dao.dart';
import 'package:flax/services/library/library_repository_impl.dart';
import 'package:flax/shared/widgets/confirm_download.dart';

const _gb = 1000 * 1000 * 1000;
const _mb = 1024 * 1024;

class _Backend extends Fake implements MusicBackend {}

/// Disk space is faked; the files are real. With no client the download itself
/// stops at once, so a batch that went ahead shows up as a task.
void main() {
  const sid = 'srv';

  group('cache service', () {
    late FlaxDatabase db;
    late LibraryDao dao;
    late ProviderContainer container;
    late Directory base;
    late int available;
    late List<DownloadSpace> asked;
    late bool answer;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      base = Directory.systemTemp.createTempSync('flax_space_');
      AudioCacheService.cachedBasePath = base.path;
      available = 50 * _gb;
      AudioCacheService.diskSpaceOf = (_) =>
          DiskSpaceInfo(totalBytes: 100 * _gb, availableBytes: available);
      asked = [];
      answer = true;

      db = FlaxDatabase.memory();
      dao = LibraryDao(db);
      final now = DateTime.utc(2026);
      await dao.upsertAlbums(const [
        Album(id: 'a', serverId: sid, name: 'A', songCount: 2),
        Album(id: 'b', serverId: sid, name: 'B', songCount: 2),
      ], now);
      await dao.upsertSongs([
        for (final id in ['a1', 'a2', 'b1', 'b2'])
          Song(
            id: id,
            serverId: sid,
            albumId: id[0],
            title: id,
            suffix: 'flac',
            size: 5 * _gb,
          ),
      ], now);
      container = ProviderContainer(
        overrides: [
          libraryDaoProvider.overrideWithValue(dao),
          libraryRepositoryProvider.overrideWithValue(
            LibraryRepositoryImpl(dao, _Backend(), sid),
          ),
          subsonicClientProvider.overrideWithValue(null),
          serverListProvider.overrideWith(
            (ref) => ServerListNotifier(
              initialServers: const [
                Server(
                  id: sid,
                  name: 'Home',
                  url: 'https://music.example.com',
                  username: 'me',
                  tokenHash: 't',
                  salt: 's',
                  isActive: true,
                ),
              ],
            ),
          ),
        ],
      );
    });

    tearDown(() async {
      await pumpEventQueue();
      container.dispose();
      AudioCacheService.cachedBasePath = null;
      AudioCacheService.diskSpaceOf = StorageManager.getDiskSpace;
      await db.close();
      base.deleteSync(recursive: true);
    });

    AudioCacheService service() => container.read(audioCacheServiceProvider);
    int started() => container.read(taskRegistryProvider).length;
    Future<bool> confirm(DownloadSpace space) async {
      asked.add(space);
      return answer;
    }

    /// Stores [id] in [folder] as last played [age] days ago.
    Future<File> store(
      String folder,
      String id, {
      int age = 0,
      int bytes = 10,
    }) async {
      final file = File(p.join(base.path, 'music', folder, sid, '$id.flac'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(bytes, 1));
      file.setLastModifiedSync(DateTime.now().subtract(Duration(days: age)));
      await dao.updateSongDownload(
        sid,
        id,
        localPath: file.path,
        state: DownloadState.complete,
      );
      return file;
    }

    Future<Song> row(String id) async => (await dao.watchSong(sid, id).first)!;

    test('starts without asking while there is plenty of room', () async {
      await service().cacheAlbum('a', confirm: confirm);

      expect(asked, isEmpty);
      expect(started(), 1);
    });

    test('asks before going over 90%, and takes no for an answer', () async {
      available = 15 * _gb;
      answer = false;

      await service().cacheAlbum('a', confirm: confirm);

      expect(asked.single.usedFractionAfter, closeTo(0.95, 0.001));
      expect(asked.single.fits, isTrue);
      expect(started(), 0);
      expect((await row('a1')).downloadState, DownloadState.none);
    });

    test('once agreed, does not ask again for about the same', () async {
      available = 15 * _gb;

      await service().cacheAlbum('a', confirm: confirm);
      await service().cacheAlbum('a', confirm: confirm);

      expect(asked, hasLength(1));
      expect(started(), 2);
    });

    test('albums already queued count toward the space', () async {
      // Each album alone would leave it at 85%; both make it 95%.
      available = 25 * _gb;

      await service().cacheAlbum('a', confirm: confirm);
      expect(asked, isEmpty);
      await service().cacheAlbum('b', confirm: confirm);

      expect(asked.single.waitingBytes, 10 * _gb);
      expect(asked.single.usedFractionAfter, closeTo(0.95, 0.001));
    });

    test('a download that does not fit never starts', () async {
      available = 8 * _gb;

      await service().cacheAlbum('a', confirm: confirm);

      expect(asked.single.fits, isFalse);
      expect(started(), 0);
    });

    test('a track counts only what it still has to fetch', () async {
      available = 12 * _gb;
      await store('offline', 'a1');
      answer = false;

      await service().cacheAlbum('a', confirm: confirm);

      expect(asked.single.neededBytes, 5 * _gb);
    });

    test('the limit removes streamed tracks, never downloads', () async {
      await container
          .read(audioCacheConfigProvider.notifier)
          .setRollingCacheLimitMb(1);
      final download = await store('offline', 'a1', age: 90, bytes: 2 * _mb);
      final older = await store('rolling', 'b1', age: 9, bytes: 700 * 1024);
      final newer = await store('rolling', 'b2', age: 1, bytes: 700 * 1024);

      await service().cacheAlbum('a');
      await pumpEventQueue();

      expect(download.existsSync(), isTrue);
      expect((await row('a1')).downloadState, DownloadState.complete);
      expect(older.existsSync(), isFalse);
      expect((await row('b1')).downloadState, DownloadState.none);
      expect(newer.existsSync(), isTrue);
    });

    test('caching an album keeps its streamed tracks as downloads', () async {
      final streamed = await store('rolling', 'a1', bytes: 64);

      await service().cacheAlbum('a');

      final kept = File((await row('a1')).localPath!);
      expect(p.split(kept.path), contains('offline'));
      expect(kept.lengthSync(), 64);
      // The player may have it open; it goes at the next launch.
      expect(streamed.existsSync(), isTrue);
      await service().reconcileLocalDownloads();
      expect(streamed.existsSync(), isFalse);
      expect((await row('a1')).localPath, kept.path);
    });

    test(
      'removing a kept track does not bring the streamed one back',
      () async {
        final streamed = await store('rolling', 'a1');
        await service().cacheAlbum('a');

        await service().removeCachedSong('a1');

        expect(streamed.existsSync(), isFalse);
        expect((await row('a1')).downloadState, DownloadState.none);
      },
    );
  });

  group('dialog', () {
    Future<List<bool>> open(
      WidgetTester tester,
      int available, {
      Locale locale = const Locale('en'),
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final answers = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => answers.add(
                  await confirmDownload(context)(
                    DownloadSpace(
                      neededBytes: 10 * _gb,
                      disk: DiskSpaceInfo(
                        totalBytes: 100 * _gb,
                        availableBytes: available,
                      ),
                    ),
                  ),
                ),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      return answers;
    }

    testWidgets('says how full it gets and offers to go ahead', (tester) async {
      final answers = await open(tester, 15 * _gb);

      expect(find.textContaining('95% full'), findsOneWidget);
      await tester.tap(find.text('Download anyway'));
      await tester.pumpAndSettle();
      expect(answers, [true]);
    });

    testWidgets('dismissing it is a no', (tester) async {
      final answers = await open(tester, 15 * _gb);

      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(answers, [false]);
    });

    testWidgets('does not offer what cannot fit', (tester) async {
      final answers = await open(tester, 8 * _gb);

      expect(find.text('Not enough storage'), findsOneWidget);
      expect(find.text('Download anyway'), findsNothing);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(answers, [false]);
    });

    testWidgets('fits a phone in German', (tester) async {
      await open(tester, 15 * _gb, locale: const Locale('de'));

      final button = find.text('Trotzdem herunterladen');
      expect(tester.getRect(button).right, lessThanOrEqualTo(390));
    });
  });
}
