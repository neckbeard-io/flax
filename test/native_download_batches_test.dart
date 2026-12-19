import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flax/core/providers/library_provider.dart';
import 'package:flax/core/providers/server_provider.dart';
import 'package:flax/core/tasks/task.dart';
import 'package:flax/core/tasks/task_registry.dart';
import 'package:flax/domain/enums.dart';
import 'package:flax/domain/models/models.dart';
import 'package:flax/domain/repositories/music_backend.dart';
import 'package:flax/services/cache/audio_cache_service.dart';
import 'package:flax/services/database/database.dart';
import 'package:flax/services/database/library_dao.dart';
import 'package:flax/services/library/library_repository_impl.dart';
import 'package:flax/services/platform/native_downloader.dart';
import 'package:flax/services/subsonic/subsonic_client.dart';

const _server = Server(
  id: 'srv',
  name: 'Home',
  url: 'https://music.example.com',
  username: 'me',
  tokenHash: 'secret',
  salt: '',
  isActive: true,
);

class _Client extends Fake implements SubsonicClient {
  @override
  Server get server => _server;

  @override
  Uri getDownloadUri(String id) =>
      Uri.parse('https://music.example.com/rest/download?id=$id');
}

class _Backend extends Fake implements MusicBackend {}

/// Android's downloader is one queue shared by every batch. These drive the
/// Dart side of it with the events the service sends, in the orders it can
/// send them when albums are cached one after another.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const methods = MethodChannel('com.flax/native_downloader');
  const events = EventChannel('com.flax/native_downloader_events');

  const sid = 'srv';
  late FlaxDatabase db;
  late LibraryDao dao;
  late ProviderContainer container;
  late Directory base;
  late List<Set<String>> batches;
  late Map<String, String> paths;
  late MockStreamHandlerEventSink sink;

  /// Runs as the downloader is asked to start, before it has answered.
  void Function()? onStart;
  late int lastBatchId;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    NativeDownloader.debugIsSupported = true;
    base = Directory.systemTemp.createTempSync('flax_batches_');
    AudioCacheService.cachedBasePath = base.path;
    batches = [];
    paths = {};
    onStart = null;

    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'startDownload') {
        final tasks = (call.arguments['tasks'] as List).cast<Map>();
        onStart?.call();
        lastBatchId = call.arguments['batchId'] as int;
        batches.add({for (final t in tasks) t['songId'] as String});
        for (final t in tasks) {
          paths[t['songId'] as String] = t['destinationPath'] as String;
        }
      }
      return true;
    });
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(onListen: (_, s) => sink = s),
    );

    db = FlaxDatabase.memory();
    dao = LibraryDao(db);
    final now = DateTime.utc(2026);
    await dao.upsertAlbums(const [
      Album(id: 'a', serverId: sid, name: 'A', songCount: 2),
      Album(id: 'b', serverId: sid, name: 'B', songCount: 2),
    ], now);
    await dao.upsertSongs([
      for (final id in ['a1', 'a2', 'b1', 'b2'])
        Song(id: id, serverId: sid, albumId: id[0], title: id, size: 10),
    ], now);
    container = ProviderContainer(
      overrides: [
        libraryDaoProvider.overrideWithValue(dao),
        libraryRepositoryProvider.overrideWithValue(
          LibraryRepositoryImpl(dao, _Backend(), sid),
        ),
        subsonicClientProvider.overrideWithValue(_Client()),
        serverListProvider.overrideWith(
          (ref) => ServerListNotifier(initialServers: const [_server]),
        ),
      ],
    );
  });

  tearDown(() async {
    await pumpEventQueue();
    container.dispose();
    NativeDownloader.debugIsSupported = null;
    AudioCacheService.cachedBasePath = null;
    messenger.setMockMethodCallHandler(methods, null);
    messenger.setMockStreamHandler(events, null);
    await db.close();
    base.deleteSync(recursive: true);
  });

  Future<void> until(bool Function() ready) async {
    for (var i = 0; i < 200 && !ready(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(ready(), isTrue, reason: 'timed out');
    await pumpEventQueue();
  }

  void store(String id) => File(paths[id]!).writeAsBytesSync([1, 2, 3]);

  void completed(String id) {
    store(id);
    sink.success({
      'type': 'task_completed',
      'songId': id,
      'serverId': sid,
      'localPath': paths[id],
    });
  }

  void queueCompleted() =>
      sink.success({'type': 'queue_completed', 'lastBatchId': lastBatchId});

  Future<Map<String, DownloadState>> states() async => {
    for (final row in await db.select(db.songs).get())
      row.id: DownloadState.values[row.downloadState],
  };

  List<TaskState> tasks() =>
      container.read(taskRegistryProvider).map((t) => t.state).toList();

  test('an album queued as another finishes still downloads', () async {
    final service = container.read(audioCacheServiceProvider);
    final a = service.cacheAlbum('a');
    await until(() => batches.length == 1);
    completed('a1');
    completed('a2');
    await a;

    // The first album's end of queue arrives as the second is handed over.
    onStart = queueCompleted;
    final b = service.cacheAlbum('b');
    await until(() => batches.length == 2);

    expect(tasks(), [TaskState.running, TaskState.done]);
    expect((await states())['b1'], DownloadState.queued);

    completed('b1');
    completed('b2');
    await b;
    await pumpEventQueue();

    expect((await states()).values, everyElement(DownloadState.complete));
    expect(tasks(), everyElement(TaskState.done));
  });

  test('albums cached together each finish with their own tracks', () async {
    final service = container.read(audioCacheServiceProvider);
    final a = service.cacheAlbum('a');
    final b = service.cacheAlbum('b');
    await until(() => batches.length == 2);

    completed('b1');
    completed('b2');
    await b;
    expect(tasks(), contains(TaskState.running));

    completed('a1');
    completed('a2');
    await a;
    await pumpEventQueue();

    expect((await states()).values, everyElement(DownloadState.complete));
  });

  test('a lost event is settled by the file when the queue ends', () async {
    final a = container.read(audioCacheServiceProvider).cacheAlbum('a');
    await until(() => batches.length == 1);
    store('a1');
    queueCompleted();
    await a;
    await pumpEventQueue();

    final after = await states();
    expect(after['a1'], DownloadState.complete);
    expect(after['a2'], DownloadState.error);
  });

  test('finishing an album counts only the tracks still missing', () async {
    await (db.update(db.songs)..where((t) => t.id.equals('a1'))).write(
      SongsCompanion(
        localPath: const Value('/music/a1'),
        downloadState: Value(DownloadState.complete.index),
      ),
    );

    final a = container.read(audioCacheServiceProvider).cacheAlbum('a');
    await until(() => batches.length == 1);
    expect(batches.single, {'a2'});
    expect(container.read(taskRegistryProvider).single.itemsTotal, 1);

    completed('a2');
    await a;
  });
}
