import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flax/core/logging/app_logger.dart';
import 'package:meta/meta.dart';

import 'package:flax/core/providers/app_in_use_provider.dart';
import 'package:flax/core/providers/connectivity_provider.dart';
import 'package:flax/core/providers/library_provider.dart';
import 'package:flax/core/providers/offline_mode_provider.dart';
import 'package:flax/core/providers/server_provider.dart';
import 'package:flax/core/tasks/task.dart';
import 'package:flax/core/tasks/task_registry.dart';
import 'package:flax/domain/enums.dart';
import 'package:flax/domain/models/models.dart';
import 'package:flax/domain/repositories/library_repository.dart';
import 'package:flax/services/cache/storage_manager.dart';
import 'package:flax/services/database/library_dao.dart';
import 'package:flax/services/network/certificate_trust.dart';
import 'package:flax/services/platform/native_downloader.dart';
import 'package:flax/services/subsonic/subsonic_client.dart';
import 'package:flax/services/transcoding/transcoding_service.dart';
import 'package:flax/shared/widgets/art_cache.dart';
import 'package:flax/shared/widgets/cover_art_cache.dart';

/// Result of an orphaned cache file cleanup pass.
class OrphanCleanupResult {
  final int filesDeleted;
  final int bytesFreed;

  const OrphanCleanupResult({
    required this.filesDeleted,
    required this.bytesFreed,
  });

  String get freedDisplayString {
    if (bytesFreed < 1024 * 1024) {
      return '${(bytesFreed / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytesFreed / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// Asks whether a download that would nearly fill the device should go ahead,
/// or says that it does not fit; see [DownloadSpace.fits].
typedef ConfirmDownload = Future<bool> Function(DownloadSpace space);

/// Configuration for the audio cache and offline storage.
class AudioCacheConfig {
  /// The most that auto-cached streamed music may take up, 0 for no limit.
  /// Downloads someone asked for are not counted and never removed for it.
  final int rollingCacheLimitMb;
  final bool autoCacheStreamed;
  final bool offlineOnlyMode;
  final int downloadConcurrency;
  final String storageLocationId;
  final String? storageLocationPath;

  const AudioCacheConfig({
    this.rollingCacheLimitMb = 5120, // 5 GB default
    this.autoCacheStreamed = false,
    this.offlineOnlyMode = false,
    this.downloadConcurrency = 4,
    this.storageLocationId = 'internal_app',
    this.storageLocationPath,
  });

  int get rollingCacheLimitGb => (rollingCacheLimitMb / 1024).round();

  String get limitDisplayString => rollingCacheLimitMb == 0
      ? 'Unlimited'
      : '${(rollingCacheLimitMb / 1024).toStringAsFixed(rollingCacheLimitMb % 1024 == 0 ? 0 : 1)} GB';

  AudioCacheConfig copyWith({
    int? rollingCacheLimitMb,
    bool? autoCacheStreamed,
    bool? offlineOnlyMode,
    int? downloadConcurrency,
    String? storageLocationId,
    String? storageLocationPath,
  }) {
    return AudioCacheConfig(
      rollingCacheLimitMb: rollingCacheLimitMb ?? this.rollingCacheLimitMb,
      autoCacheStreamed: autoCacheStreamed ?? this.autoCacheStreamed,
      offlineOnlyMode: offlineOnlyMode ?? this.offlineOnlyMode,
      downloadConcurrency: downloadConcurrency ?? this.downloadConcurrency,
      storageLocationId: storageLocationId ?? this.storageLocationId,
      storageLocationPath: storageLocationPath ?? this.storageLocationPath,
    );
  }
}

class AudioCacheConfigNotifier extends StateNotifier<AudioCacheConfig> {
  static const _limitKey = 'flax_rolling_cache_limit_mb';
  static const _autoCacheKey = 'flax_auto_cache_streamed';
  static const _offlineOnlyKey = 'flax_offline_only_mode';
  static const _concurrencyKey = 'flax_audio_download_concurrency';
  static const _locationIdKey = 'flax_audio_cache_volume_id';
  static const _locationPathKey = 'flax_audio_cache_custom_path';

  AudioCacheConfigNotifier() : super(const AudioCacheConfig()) {
    _loading = _load();
  }

  late final Future<void> _loading;

  /// The configuration, once the saved one has been read.
  ///
  /// [state] starts at the defaults, and the saved configuration replaces it a
  /// moment later. Anything that acts on it as soon as the app starts has to
  /// wait for it: the first track played after each launch read the default
  /// rather than the saved Auto-Cache choice, and was cached against it.
  Future<AudioCacheConfig> get loaded async {
    await _loading;
    return state;
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      state = AudioCacheConfig(
        rollingCacheLimitMb: prefs.getInt(_limitKey) ?? 5120,
        autoCacheStreamed: prefs.getBool(_autoCacheKey) ?? false,
        offlineOnlyMode: prefs.getBool(_offlineOnlyKey) ?? false,
        downloadConcurrency: prefs.getInt(_concurrencyKey) ?? 4,
        storageLocationId: prefs.getString(_locationIdKey) ?? 'internal_app',
        storageLocationPath: prefs.getString(_locationPathKey),
      );
    } catch (_) {}
  }

  Future<void> setRollingCacheLimitMb(int limitMb) async {
    state = state.copyWith(rollingCacheLimitMb: limitMb);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_limitKey, limitMb);
  }

  Future<void> setRollingCacheLimitGb(double gb) async {
    final mb = (gb * 1024).round();
    await setRollingCacheLimitMb(mb);
  }

  Future<void> setAutoCacheStreamed(bool enabled) async {
    state = state.copyWith(autoCacheStreamed: enabled);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoCacheKey, enabled);
  }

  Future<void> setOfflineOnlyMode(bool offlineOnly) async {
    state = state.copyWith(offlineOnlyMode: offlineOnly);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_offlineOnlyKey, offlineOnly);
  }

  Future<void> setDownloadConcurrency(int concurrency) async {
    state = state.copyWith(downloadConcurrency: concurrency);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_concurrencyKey, concurrency);
  }

  Future<void> setStorageLocation(String locationId, String path) async {
    state = state.copyWith(
      storageLocationId: locationId,
      storageLocationPath: path,
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_locationIdKey, locationId);
    await prefs.setString(_locationPathKey, path);
  }
}

final audioCacheConfigProvider =
    StateNotifierProvider<AudioCacheConfigNotifier, AudioCacheConfig>((ref) {
      return AudioCacheConfigNotifier();
    });

final audioCacheServiceProvider = Provider<AudioCacheService>((ref) {
  return AudioCacheService(ref);
});

/// Progress metrics for an individually downloading track.
class SongDownloadProgress {
  final int bytesDownloaded;
  final int totalBytes;
  final int speedBytesPerSec;

  const SongDownloadProgress({
    this.bytesDownloaded = 0,
    this.totalBytes = 0,
    this.speedBytesPerSec = 0,
  });

  double? get fraction =>
      totalBytes > 0 ? (bytesDownloaded / totalBytes).clamp(0.0, 1.0) : null;
}

final songDownloadProgressProvider =
    NotifierProvider<
      SongDownloadProgressNotifier,
      Map<String, SongDownloadProgress>
    >(SongDownloadProgressNotifier.new);

class SongDownloadProgressNotifier
    extends Notifier<Map<String, SongDownloadProgress>> {
  @override
  Map<String, SongDownloadProgress> build() => const {};

  void updateProgress(String songId, SongDownloadProgress progress) {
    state = {...state, songId: progress};
  }

  void removeSong(String songId) {
    if (!state.containsKey(songId)) return;
    final next = Map<String, SongDownloadProgress>.from(state)..remove(songId);
    state = next;
  }

  void clear() {
    if (state.isNotEmpty) state = const {};
  }
}

/// Audio caching and offline synchronization service.
class AudioCacheService {
  final Ref _ref;
  final Dio _dio;

  static String? _cachedBasePath;

  /// The configured cache location, when it was missing at resolution and the
  /// cache fell back to internal storage.
  static String? _missingVolumePath;

  /// Visible for testing to clear or override the cached base path.
  @visibleForTesting
  static set cachedBasePath(String? path) {
    _cachedBasePath = path;
    _missingVolumePath = null;
  }

  /// Whether a download that cannot be found really is gone.
  ///
  /// False until the cache location has been resolved — startup no longer
  /// waits on that indefinitely (see bootstrap) — and false while the
  /// configured location (an SD card, USB drive or network share) is missing.
  /// Either way lookups come back empty because the files are somewhere the app
  /// cannot see right now, and resetting downloads on that evidence wiped the
  /// offline library whenever a card was briefly unmounted.
  static bool get canTrustMissingFiles =>
      _cachedBasePath != null && _missingVolumePath == null;

  /// Initializes the local audio cache base directory path.
  static Future<void> initialize({
    void Function(String missingPath)? onMissingVolume,
  }) async {
    String? missing;
    _cachedBasePath = await StorageManager.resolveActiveCacheBasePath(
      onMissingVolume: (path) {
        missing = path;
        onMissingVolume?.call(path);
      },
    );
    _missingVolumePath = missing;
    final dir = Directory(_cachedBasePath!);
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
  }

  /// Synchronously checks if a song audio file exists in offline or rolling cache.
  static String? findCachedSongPathSync(
    String serverId,
    String songId, [
    String? suffix,
  ]) {
    final base = _cachedBasePath;
    if (base == null) return null;
    final exts = [
      if (suffix != null && suffix.isNotEmpty) suffix,
      'flac',
      'mp3',
      'opus',
      'm4a',
      'aac',
      'ogg',
      'wav',
    ];
    // Check offline (pinned)
    for (final ext in exts) {
      final f = File(
        p.join(base, 'music', 'offline', serverId, '$songId.$ext'),
      );
      if (f.existsSync() && f.lengthSync() > 0) {
        touchCachedSongSync(f.path);
        return f.path;
      }
    }
    // Check rolling / streaming cache
    for (final ext in exts) {
      final fRolling = File(
        p.join(base, 'music', 'rolling', serverId, '$songId.$ext'),
      );
      if (fRolling.existsSync() && fRolling.lengthSync() > 0) {
        touchCachedSongSync(fRolling.path);
        return fRolling.path;
      }
      final fCache = File(
        p.join(base, 'music', 'cache', serverId, '$songId.$ext'),
      );
      if (fCache.existsSync() && fCache.lengthSync() > 0) {
        touchCachedSongSync(fCache.path);
        return fCache.path;
      }
    }
    return null;
  }

  /// Touches a cached file's modified time to maintain accurate LRU ranking.
  static void touchCachedSongSync(String filePath) {
    try {
      File(filePath).setLastModifiedSync(DateTime.now());
    } catch (_) {}
  }

  /// Reconciles database records against physical files on disk.
  /// Prunes ghost downloads whose audio files are missing, repairs paths
  /// to existing cached files, and discovers completed files on disk.
  Future<void> reconcileLocalDownloads() async {
    if (!canTrustMissingFiles) {
      // Reconciliation runs once, right after launch, which also makes it the
      // place a location found missing during startup gets reported — the
      // static initialize() that found it has no way to raise the warning.
      final missing = _missingVolumePath;
      if (missing != null) {
        _ref.read(missingStorageWarningProvider.notifier).state = missing;
      }
      AppLogger.w(
        'AudioCache',
        missing != null
            ? 'Skipping download reconciliation: storage at $missing is missing'
            : 'Skipping download reconciliation: cache location not resolved',
      );
      return;
    }
    try {
      final dao = _ref.read(libraryDaoProvider);
      final servers = _ref.read(serverListProvider);
      final serverIds = servers.map((s) => s.id).toSet();
      final activeServer = _ref.read(activeServerProvider);
      if (activeServer != null) {
        serverIds.add(activeServer.id);
      }

      for (final serverId in serverIds) {
        await _dropKeptAutoCaches(serverId);
        final downloadedSongs = await dao.getDownloadedSongs(serverId);
        for (final song in downloadedSongs) {
          final currentPath = song.localPath;
          if (currentPath != null &&
              File(currentPath).existsSync() &&
              File(currentPath).lengthSync() > 0) {
            continue;
          }

          // Check if it exists in offline or rolling cache under current base path
          final resolved = findCachedSongPathSync(
            song.serverId,
            song.id,
            song.suffix,
          );
          if (resolved != null &&
              File(resolved).existsSync() &&
              File(resolved).lengthSync() > 0) {
            await dao.updateSongDownload(
              song.serverId,
              song.id,
              localPath: resolved,
              state: DownloadState.complete,
            );
          } else {
            // File does not exist anywhere on disk - reset ghost download
            AppLogger.i(
              'AudioCache',
              'Reconciling ghost download: song ${song.id} (${song.title}) missing on disk, resetting state to none',
            );
            await dao.updateSongDownload(
              song.serverId,
              song.id,
              localPath: null,
              state: DownloadState.none,
            );
          }
        }

        // Also check if any files physically exist in music/offline/<serverId>/
        // that are not marked complete in DB
        try {
          final offlineDir = await _getMusicDir(serverId, isPinned: true);
          if (offlineDir.existsSync()) {
            for (final entity in offlineDir.listSync()) {
              if (entity is File &&
                  !entity.path.endsWith('.tmp') &&
                  entity.lengthSync() > 0) {
                final songId = p.basenameWithoutExtension(entity.path);
                final song = await dao.watchSong(serverId, songId).first;
                if (song != null &&
                    (song.downloadState != DownloadState.complete ||
                        song.localPath != entity.path)) {
                  AppLogger.i(
                    'AudioCache',
                    'Reconciling physical file: linking song $songId (${song.title}) to ${entity.path}',
                  );
                  await dao.updateSongDownload(
                    serverId,
                    songId,
                    localPath: entity.path,
                    state: DownloadState.complete,
                  );
                }
              }
            }
          }
        } catch (_) {}
      }
    } catch (e, st) {
      AppLogger.w(
        'AudioCache',
        'reconcileLocalDownloads failed: $e',
        error: e,
        stackTrace: st,
      );
    }
  }

  AudioCacheService(this._ref, {Dio? dio})
    : _dio = dio ?? _createDefaultDio(() => _ref.read(activeServerProvider));

  /// [server] is read per connection: downloads go to the active server's
  /// effective URL, which changes with the server and the network.
  static Dio _createDefaultDio(Server? Function() server) {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 60),
        sendTimeout: const Duration(seconds: 60),
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.maxConnectionsPerHost = 16;
        client.idleTimeout = const Duration(seconds: 60);
        client.badCertificateCallback = (cert, host, port) {
          final active = server();
          return active != null && acceptsAnyCertificate(active, host, port);
        };
        return client;
      },
    );
    return dio;
  }

  Future<Directory> _getBaseDir() async {
    if (_cachedBasePath != null) {
      final dir = Directory(_cachedBasePath!);
      if (!dir.existsSync()) {
        await dir.create(recursive: true);
      }
      return dir;
    }
    String? missing;
    _cachedBasePath = await StorageManager.resolveActiveCacheBasePath(
      onMissingVolume: (path) {
        missing = path;
        _ref.read(missingStorageWarningProvider.notifier).state = path;
      },
    );
    _missingVolumePath = missing;
    final dir = Directory(_cachedBasePath!);
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> _getMusicDir(
    String serverId, {
    required bool isPinned,
  }) async {
    final base = await _getBaseDir();
    final sub = isPinned ? 'offline' : 'rolling';
    final dir = Directory(p.join(base.path, 'music', sub, serverId));
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> _getLyricsDir(String serverId) async {
    final base = await _getBaseDir();
    final dir = Directory(p.join(base.path, 'lyrics', serverId));
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Downloads a track someone asked to keep.
  Future<void> downloadSong(Song song, {ConfirmDownload? confirm}) async {
    await _keepAutoCached([song]);
    if (!await _hasRoomFor([song], confirm)) return;
    await cacheSong(song, isPinned: true);
  }

  /// Downloads and caches a single song's audio file and cascades metadata/lyrics.
  Future<String?> cacheSong(
    Song song, {
    bool isPinned = true,
    TaskHandle? parentHandle,
    CancelToken? cancelToken,
    void Function(int bytesDownloaded)? onProgressDelta,
  }) async {
    final client = _ref.read(subsonicClientProvider);
    final dao = _ref.read(libraryDaoProvider);
    final repo = _ref.read(libraryRepositoryProvider);
    final server = _ref.read(activeServerProvider);
    if (client == null || repo == null) return null;

    final serverId = song.serverId;

    // Resolve download parameters (respects server-side offline transcoding configuration)
    final transcodeParams = server != null
        ? TranscodingService.resolveDownloadParameters(server: server)
        : const TranscodeParameters.original();

    final ext = transcodeParams.isTranscoded && transcodeParams.format != null
        ? transcodeParams.format!
        : (song.suffix?.isNotEmpty == true ? song.suffix! : 'mp3');

    final musicDir = await _getMusicDir(serverId, isPinned: isPinned);
    final destFile = File(p.join(musicDir.path, '${song.id}.$ext'));

    // Check disk safety headroom prior to download
    final base = await _getBaseDir();
    final estimatedBytes =
        song.size ?? (10 * 1024 * 1024); // 10 MB fallback estimate
    if (!StorageManager.isDiskSpaceSafe(
      base.path,
      additionalBytes: estimatedBytes,
    )) {
      // Free space is tight: auto-cached tracks make way.
      await _trimAutoCache(serverId, targetBytesToFree: estimatedBytes);
    }

    if (!StorageManager.isDiskSpaceSafe(
      base.path,
      additionalBytes: estimatedBytes,
    )) {
      AppLogger.w(
        'AudioCache',
        'Storage space is critically low. Aborting download for song ${song.id}',
      );
      if (isPinned) {
        await dao.updateSongDownload(
          serverId,
          song.id,
          localPath: null,
          state: DownloadState.error,
        );
      }
      return null;
    }

    final taskRegistry = _ref.read(taskRegistryProvider.notifier);
    final songCancelToken = cancelToken ?? CancelToken();
    final isStandAloneTask = isPinned && parentHandle == null;
    final handle = isStandAloneTask
        ? taskRegistry.start(
            kind: TaskKind.audioDownload,
            label: 'Downloading "${song.title}"',
            serverId: serverId,
            onCancel: () => songCancelToken.cancel(),
          )
        : parentHandle;

    if (isStandAloneTask) {
      handle?.enumerated(items: 1);
      if (NativeDownloader.isSupported) {
        await _cacheSongsNative(
          [song],
          isPinned: isPinned,
          handle: handle,
          cancelToken: songCancelToken,
        );
        if (destFile.existsSync() && destFile.lengthSync() > 0) {
          return destFile.path;
        }
        return null;
      }
    }

    if (!isPinned) autoCaching.add(song.id);
    try {
      // Mark as downloading
      await dao.updateSongDownload(
        serverId,
        song.id,
        localPath: destFile.path,
        state: DownloadState.downloading,
      );

      if (!destFile.existsSync() || destFile.lengthSync() == 0) {
        final downloadUri = transcodeParams.isTranscoded
            ? client.getStreamUri(
                song.id,
                maxBitRate: transcodeParams.maxBitRate,
                format: transcodeParams.format,
              )
            : client.getDownloadUri(song.id);

        final tempFile = File('${destFile.path}.tmp');
        var lastReportedBytes = 0;
        var lastProgressTime = DateTime.now();
        var lastSpeedBytes = 0;
        var lastSpeedTime = DateTime.now();
        var trackSpeed = 0;

        await _dio.download(
          downloadUri.toString(),
          tempFile.path,
          cancelToken: songCancelToken,
          options: Options(
            headers: const {
              'Connection': 'keep-alive',
              'Accept-Encoding': 'identity',
            },
          ),
          onReceiveProgress: (received, total) {
            final delta = received - lastReportedBytes;
            final now = DateTime.now();
            final isDone = total > 0 && received >= total;

            final speedElapsed = now.difference(lastSpeedTime).inMilliseconds;
            if (speedElapsed >= 500) {
              final speedDelta = received - lastSpeedBytes;
              final instant = speedElapsed > 0
                  ? (speedDelta * 1000) ~/ speedElapsed
                  : 0;
              trackSpeed = trackSpeed == 0
                  ? instant
                  : ((trackSpeed * 3 + instant) ~/ 4);
              lastSpeedBytes = received;
              lastSpeedTime = now;
            } else if (trackSpeed == 0 && speedElapsed > 0) {
              trackSpeed = (received * 1000) ~/ speedElapsed;
            }

            _ref
                .read(songDownloadProgressProvider.notifier)
                .updateProgress(
                  song.id,
                  SongDownloadProgress(
                    bytesDownloaded: received,
                    totalBytes: total,
                    speedBytesPerSec: trackSpeed,
                  ),
                );

            if (delta > 0 &&
                (isDone ||
                    now.difference(lastProgressTime).inMilliseconds >= 100)) {
              lastReportedBytes = received;
              lastProgressTime = now;
              onProgressDelta?.call(delta);
            }
            if (isStandAloneTask) {
              if (total > 0) {
                handle?.enumerated(items: 1, bytes: total);
              }
              if (isDone ||
                  now.difference(lastProgressTime).inMilliseconds >= 100) {
                handle?.progress(bytes: received);
              }
            }
          },
        );

        if (tempFile.existsSync()) {
          final finalSize = tempFile.lengthSync();
          if (finalSize > lastReportedBytes) {
            onProgressDelta?.call(finalSize - lastReportedBytes);
          }
          if (destFile.existsSync()) destFile.deleteSync();
          await tempFile.rename(destFile.path);
        }
      }

      // Mark as complete in database
      await dao.updateSongDownload(
        serverId,
        song.id,
        localPath: destFile.path,
        state: DownloadState.complete,
      );

      // Cascade full hierarchy metadata: lyrics, covers, album metadata, artist bio & avatar
      _cacheSongHierarchyMetadata(
        client: client,
        dao: dao,
        repo: repo,
        serverId: serverId,
        song: song,
      ).ignore();

      // Auto-caching is what grows the rolling cache, and it never used to
      // check the limit itself.
      if (!isPinned) _trimAutoCache(serverId).ignore();

      if (isStandAloneTask) {
        handle?.progress(items: 1);
        handle?.complete();
      }

      return destFile.path;
    } catch (e) {
      AppLogger.w('AudioCache', 'Failed to cache song ${song.id}: $e');
      await dao.updateSongDownload(
        serverId,
        song.id,
        localPath: null,
        state: DownloadState.error,
      );
      if (isStandAloneTask) {
        if (songCancelToken.isCancelled) {
          // Handled by taskRegistry cancel
        } else {
          handle?.fail(e);
        }
      }
      return null;
    } finally {
      if (!isPinned) autoCaching.remove(song.id);
      _ref.read(songDownloadProgressProvider.notifier).removeSong(song.id);
    }
  }

  Future<void> _cacheSongHierarchyMetadata({
    required SubsonicClient client,
    required LibraryDao dao,
    LibraryRepository? repo,
    required String serverId,
    required Song song,
  }) async {
    try {
      // 1. Lyrics
      _cacheLyrics(client, serverId, song).ignore();

      // 2. Track / Album Cover Art
      if (song.coverArtId != null) {
        _storeCoverForOffline(client, song.coverArtId!).ignore();
      }

      // 3. Album Metadata & Sleeve
      if (song.albumId != null) {
        final refreshFuture = repo != null
            ? repo.refreshAlbum(song.albumId!)
            : Future<void>.value();
        refreshFuture.then((_) async {
          final album = await dao.watchAlbum(serverId, song.albumId!).first;
          if (album != null) {
            if (album.coverArtId != null &&
                album.coverArtId != song.coverArtId) {
              _storeCoverForOffline(client, album.coverArtId!).ignore();
            }
            // A compilation's track has its own artist; the album's is lineage
            // too, or the album page has no artist offline.
            if (album.artistId != null && album.artistId != song.artistId) {
              _cacheArtistMetadata(
                client,
                dao,
                repo,
                serverId,
                album.artistId!,
              ).ignore();
            }
          }
        }).ignore();
      }

      // 4. Artist Metadata, Biography, MusicBrainz ID & Avatar Photo
      if (song.artistId != null && song.artistId!.isNotEmpty) {
        _cacheArtistMetadata(
          client,
          dao,
          repo,
          serverId,
          song.artistId!,
        ).ignore();
      }
    } catch (_) {}
  }

  /// Stores a cover for offline use under its stable name.
  ///
  /// These used to be fetched with `downloadFile(url)`, which files them under
  /// the request URL — and that URL carried a fresh salt every time, so no
  /// screen could ever find what a download had stored.
  ///
  /// The size is the configured metadata quality, or medium when cover caching
  /// is switched off: a download asks for the item offline, art included.
  Future<void> _storeCoverForOffline(
    SubsonicClient client,
    String coverArtId, {
    bool artist = false,
  }) {
    final size = _offlineCoverSize(artist: artist);
    return CoverArtCache.storeForOffline(
      _ref.read(artCacheProvider),
      coverArtId: coverArtId,
      size: size,
      url: client.getCoverArtUri(coverArtId, size: size),
    );
  }

  int? _offlineCoverSize({required bool artist}) {
    final config = _ref.read(activeServerProvider)?.metadataCacheConfig;
    final quality = artist ? config?.artistArtQuality : config?.albumArtQuality;
    return quality == null || quality == MetadataQuality.disabled
        ? MetadataQuality.medium.requestSize
        : quality.requestSize;
  }

  /// Stores a track's lyrics, or an empty file when the server has none, so
  /// [repairOfflineLineage] asks once. A request that fails leaves no file, and
  /// the next repair asks again.
  Future<void> _cacheLyrics(
    SubsonicClient client,
    String serverId,
    Song song,
  ) async {
    try {
      final lyricsDir = await _getLyricsDir(serverId);
      final lrcFile = File(p.join(lyricsDir.path, '${song.id}.lrc'));
      if (lrcFile.existsSync()) return;

      final structured = await client.getSongLyrics(song.id);
      if (structured != null && structured.lines.isNotEmpty) {
        final buffer = StringBuffer();
        for (final line in structured.lines) {
          final ms = line.start?.inMilliseconds ?? 0;
          final min = (ms ~/ 60000).toString().padLeft(2, '0');
          final sec = ((ms % 60000) ~/ 1000).toString().padLeft(2, '0');
          final hundredths = ((ms % 1000) ~/ 10).toString().padLeft(2, '0');
          buffer.writeln('[$min:$sec.$hundredths]${line.text}');
        }
        await lrcFile.writeAsString(buffer.toString());
        return;
      }
      String? plain;
      if (song.artistName != null && song.title.isNotEmpty) {
        try {
          plain = await client.getLyrics(
            artist: song.artistName,
            title: song.title,
          );
        } on SubsonicException {
          // The server answered: it has none to give.
        }
      }
      await lrcFile.writeAsString(plain ?? '');
    } catch (e) {
      AppLogger.w('AudioCache', 'Could not store lyrics for ${song.id}: $e');
    }
  }

  Future<void> _cacheArtistMetadata(
    SubsonicClient client,
    LibraryDao dao,
    LibraryRepository? repo,
    String serverId,
    String artistId,
  ) async {
    try {
      if (repo != null) {
        await repo.refreshArtist(artistId);
      }
      final artist = await dao.watchArtist(serverId, artistId).first;
      if (artist != null && artist.coverArtId != null) {
        await _storeCoverForOffline(client, artist.coverArtId!, artist: true);
      }

      // No answer leaves the biography unset, for the next repair. An empty one
      // says the server was asked and has none.
      final info = await client.getArtistInfoParsed(artistId);
      if (info != null && artist != null) {
        final updated = artist.copyWith(
          biography: info.biography ?? artist.biography ?? '',
          musicBrainzId: info.musicBrainzId ?? artist.musicBrainzId,
          imageUrl: info.bestImageUrl ?? artist.imageUrl,
        );
        await dao.upsertArtists([updated], DateTime.now());
        if (info.bestImageUrl != null) {
          await _storeArtistPhoto(info.bestImageUrl!);
        }
      }
    } catch (e) {
      AppLogger.w('AudioCache', 'Could not store artist $artistId: $e');
    }
  }

  /// Stores an artist photo under its URL, which is how `ArtistPhoto` finds it.
  Future<void> _storeArtistPhoto(String url) async {
    try {
      final cache = _ref.read(artCacheProvider);
      if (await cache.getFileFromCache(url) == null) {
        await cache.downloadFile(url);
      }
    } catch (e) {
      AppLogger.w('AudioCache', 'Could not store an artist photo: $e');
    }
  }

  /// The least time between completed [repairOfflineLineage] runs. A failed
  /// fetch waits this long to be tried again.
  static const _lineageRepairInterval = Duration(hours: 6);

  /// Set once biographies marked as having none were asked about again; see
  /// [repairOfflineLineage].
  static const _bioRecheckedPrefKey = 'flax_lineage_bio_rechecked_v1';

  DateTime? _lineageRepairedAt;
  bool _repairingLineage = false;

  /// Only with someone using flax and the server wanted (#192), and rechecked
  /// between fetches, so it stops as the car goes offline.
  bool get _mayRepairLineage =>
      !_ref.read(isOfflineModeProvider) && _ref.read(appInUseProvider);

  /// Fetches whatever the active server's downloaded tracks are missing: covers,
  /// album and artist records, biographies, artist photos and lyrics.
  ///
  /// A download's own metadata fetches run once and in the background, so one
  /// that fails, or a process that dies before the downloader reports back,
  /// leaves a track that plays offline without the rest of it. This compares
  /// what is stored with what should be and asks only for the difference, so
  /// callers can call it freely. It waits for Wi-Fi or Ethernet: on a phone
  /// that has never run it, the difference can be a lot of art.
  ///
  /// Returns how many items it tried to fetch.
  Future<int> repairOfflineLineage() async {
    if (_repairingLineage) return 0;
    final last = _lineageRepairedAt;
    if (last != null &&
        DateTime.now().difference(last) < _lineageRepairInterval) {
      return 0;
    }
    final client = _ref.read(subsonicClientProvider);
    final repo = _ref.read(libraryRepositoryProvider);
    final server = _ref.read(activeServerProvider);
    if (client == null || repo == null || server == null) return 0;
    if (!_mayRepairLineage) return 0;

    _repairingLineage = true;
    try {
      final network = await readCurrentConnectivity(_ref);
      if (network.contains(ConnectivityResult.mobile) &&
          !network.contains(ConnectivityResult.wifi) &&
          !network.contains(ConnectivityResult.ethernet)) {
        return 0;
      }
      return await _fillLineageGaps(client, repo, server);
    } catch (e, st) {
      AppLogger.w(
        'AudioCache',
        'Repairing offline metadata failed: $e',
        error: e,
        stackTrace: st,
      );
      return 0;
    } finally {
      _repairingLineage = false;
    }
  }

  Future<int> _fillLineageGaps(
    SubsonicClient client,
    LibraryRepository repo,
    Server server,
  ) async {
    final serverId = server.id;
    final dao = _ref.read(libraryDaoProvider);
    final workers = server.metadataCacheConfig.concurrency.clamp(1, 24);
    final songs = await dao.getDownloadedSongs(serverId);

    // Album records first: they name the album's cover and its artist.
    Future<Map<String, Album>> readAlbums() async => {
      for (final album in await dao.getAllAlbums(serverId)) album.id: album,
    };
    var albums = await readAlbums();
    final missingAlbums = {
      for (final song in songs)
        if (song.albumId != null && !albums.containsKey(song.albumId))
          song.albumId!,
    };
    if (missingAlbums.isNotEmpty) {
      final finished = await _runLineageJobs([
        for (final id in missingAlbums)
          () => repo.refreshAlbum(id, force: true),
      ], workers);
      if (!finished) return missingAlbums.length;
      albums = await readAlbums();
    }

    final prefs = await SharedPreferences.getInstance();
    final bioRechecked = prefs.getBool(_bioRecheckedPrefKey) ?? false;
    final index = await _ref.read(coverIndexReaderProvider)();
    final jobs = <Future<void> Function()>[];

    final wantedCovers = <String>{};
    void wantCover(String? id, {bool artist = false}) {
      if (id == null || id.isEmpty || !wantedCovers.add(id)) return;
      final size = _offlineCoverSize(artist: artist);
      final stored = CoverArtCache.findIn(index, id, preferredSize: size);
      if (stored == null || !CoverArtCache.isAtLeast(stored.size, size)) {
        jobs.add(() => _storeCoverForOffline(client, id, artist: artist));
      }
    }

    final artistIds = <String>{};
    for (final song in songs) {
      wantCover(song.coverArtId);
      final album = albums[song.albumId];
      wantCover(album?.coverArtId);
      for (final id in [song.artistId, album?.artistId]) {
        if (id != null && id.isNotEmpty) artistIds.add(id);
      }
    }

    final artists = {
      for (final artist in await dao.getAllArtists(serverId)) artist.id: artist,
    };
    for (final id in artistIds) {
      final artist = artists[id];
      // Until now a sync that failed to reach the server recorded "no
      // biography", so those are each asked about once more.
      if (artist == null ||
          artist.biography == null ||
          (!bioRechecked && artist.biography!.isEmpty)) {
        jobs.add(() => _cacheArtistMetadata(client, dao, repo, serverId, id));
        continue;
      }
      wantCover(artist.coverArtId, artist: true);
      final photo = artist.imageUrl;
      if (photo != null && photo.isNotEmpty && index.fileOf(photo) == null) {
        jobs.add(() => _storeArtistPhoto(photo));
      }
    }

    for (final playlist in await dao.watchDownloadedPlaylists(serverId).first) {
      wantCover(playlist.coverArtId);
    }

    final lyricsDir = await _getLyricsDir(serverId);
    final storedLyrics = {
      await for (final entity in lyricsDir.list()) p.basename(entity.path),
    };
    for (final song in songs) {
      if (!storedLyrics.contains('${song.id}.lrc')) {
        jobs.add(() => _cacheLyrics(client, serverId, song));
      }
    }

    final finished = await _runLineageJobs(jobs, workers);
    final tried = missingAlbums.length + jobs.length;
    if (finished) {
      _lineageRepairedAt = DateTime.now();
      await prefs.setBool(_bioRecheckedPrefKey, true);
    }
    if (tried > 0) {
      AppLogger.i(
        'AudioCache',
        'Offline metadata: fetched $tried missing items for ${songs.length} '
            'downloaded tracks${finished ? '' : ', then stopped early'}',
      );
    }
    return tried;
  }

  /// Runs [jobs] on [workers] at a time. False when it stopped before the end.
  Future<bool> _runLineageJobs(
    List<Future<void> Function()> jobs,
    int workers,
  ) async {
    var next = 0;
    var finished = true;
    Future<void> worker() async {
      while (next < jobs.length) {
        if (!_mayRepairLineage) {
          finished = false;
          return;
        }
        try {
          await jobs[next++]();
        } catch (e) {
          AppLogger.w('AudioCache', 'Offline metadata fetch failed: $e');
        }
      }
    }

    await Future.wait([for (var i = 0; i < workers; i++) worker()]);
    return finished;
  }

  /// The album's whole track list, fetched from the server when the library
  /// holds fewer than [expectedCount] of its tracks.
  ///
  /// A track can reach the library without the rest of its album: from random
  /// songs, a search or favorites. Downloading what the library held then
  /// saved only those tracks, so an album downloaded from its artist's page
  /// could arrive as one song out of thirteen.
  Future<List<Song>> _albumTrackList(
    LibraryRepository repo,
    String albumId,
    int expectedCount,
  ) async {
    final songs = await repo.watchAlbumSongs(albumId).first;
    if (songs.isNotEmpty && songs.length >= expectedCount) return songs;
    await repo.refreshAlbum(albumId);
    return repo.watchAlbumSongs(albumId).first;
  }

  /// Caches all songs in an album.
  Future<void> cacheAlbum(
    String albumId, {
    bool isPinned = true,
    ConfirmDownload? confirm,
  }) async {
    final repo = _ref.read(libraryRepositoryProvider);
    if (repo == null) return;
    final dao = _ref.read(libraryDaoProvider);

    var album = await repo.watchAlbum(albumId).first;
    final songs = await _albumTrackList(repo, albumId, album?.songCount ?? 0);
    if (songs.isEmpty) return;
    if (isPinned) {
      await _keepAutoCached(songs);
      if (!await _hasRoomFor(songs, confirm)) return;
    }

    album ??= await repo.watchAlbum(albumId).first;
    if (album?.artistId != null) {
      final client = _ref.read(subsonicClientProvider);
      if (client != null) {
        _cacheArtistMetadata(
          client,
          dao,
          repo,
          songs.first.serverId,
          album!.artistId!,
        ).ignore();
      }
    }
    await _downloadSongs(
      songs,
      label: 'Caching "${album?.name ?? 'Album'}"',
      isPinned: isPinned,
    );
  }

  /// Caches a playlist: its current track list, each distinct track once, and
  /// its own cover, which belongs to no album and so comes with no track.
  ///
  /// [label] is what the activity indicator shows. The caller passes it because
  /// only a widget can translate it.
  Future<void> cachePlaylist(
    String playlistId, {
    required String label,
    ConfirmDownload? confirm,
  }) async {
    final repo = _ref.read(libraryRepositoryProvider);
    if (repo == null) return;

    await repo.refreshPlaylist(playlistId);
    final songs = {
      for (final song in await repo.watchPlaylistSongs(playlistId).first)
        song.id: song,
    }.values.toList();
    if (songs.isEmpty) return;
    await _keepAutoCached(songs);
    if (!await _hasRoomFor(songs, confirm)) return;

    final coverArtId = (await repo.watchPlaylist(playlistId).first)?.coverArtId;
    final client = _ref.read(subsonicClientProvider);
    if (client != null && coverArtId != null) {
      _storeCoverForOffline(client, coverArtId).ignore();
    }

    await _downloadSongs(songs, label: label, isPinned: true);
  }

  /// Downloads [songs], which must not be empty, as one task. Shared by
  /// everything that caches a fixed list of tracks.
  Future<void> _downloadSongs(
    List<Song> songs, {
    required String label,
    required bool isPinned,
  }) async {
    final dao = _ref.read(libraryDaoProvider);
    final taskRegistry = _ref.read(taskRegistryProvider.notifier);
    final cancelToken = CancelToken();
    final handle = isPinned
        ? taskRegistry.start(
            kind: TaskKind.audioDownload,
            label: label,
            serverId: songs.first.serverId,
            onCancel: () => cancelToken.cancel(),
          )
        : null;

    final totalBytesKnown = songs.fold<int>(0, (sum, s) => sum + (s.size ?? 0));
    final hasTotalBytes =
        totalBytesKnown > 0 &&
        songs.every((s) => s.size != null && s.size! > 0);

    handle?.enumerated(
      items: songs.length,
      bytes: hasTotalBytes ? totalBytesKnown : null,
    );

    final unpinnedSongs = songs
        .where((s) => s.downloadState != DownloadState.complete)
        .toList();
    if (isPinned && unpinnedSongs.isNotEmpty) {
      await dao.updateSongsDownloadState(
        songs.first.serverId,
        unpinnedSongs.map((s) => s.id).toList(),
        state: DownloadState.queued,
      );
    }

    if (NativeDownloader.isSupported && isPinned) {
      await _cacheSongsNative(
        songs,
        isPinned: isPinned,
        handle: handle,
        cancelToken: cancelToken,
      );
      return;
    }

    final concurrency = _ref
        .read(audioCacheConfigProvider)
        .downloadConcurrency
        .clamp(1, 16);
    var currentIndex = 0;
    var doneCount = 0;
    var totalBytes = 0;
    var lastProgressUpdate = DateTime.now();

    void updateProgress({bool force = false}) {
      final now = DateTime.now();
      if (force || now.difference(lastProgressUpdate).inMilliseconds >= 100) {
        lastProgressUpdate = now;
        handle?.progress(items: doneCount, bytes: totalBytes);
      }
    }

    // [songs] was read before anything downloaded, so its states can't say what
    // has finished since. A cancel resets only what this set doesn't hold.
    final finished = <String>{};

    Future<void> worker() async {
      while (!cancelToken.isCancelled && handle?.isCanceled != true) {
        final i = currentIndex++;
        if (i >= songs.length) break;
        final song = songs[i];
        handle?.note('Track ${doneCount + 1}/${songs.length}: "${song.title}"');
        final path = await cacheSong(
          song,
          isPinned: isPinned,
          parentHandle: handle,
          cancelToken: cancelToken,
          onProgressDelta: (bytesDelta) {
            totalBytes += bytesDelta;
            updateProgress();
          },
        );
        if (path != null) {
          doneCount++;
          finished.add(song.id);
        }
        updateProgress(force: true);
      }
    }

    final workerCount = concurrency.clamp(1, songs.length);
    await Future.wait(List.generate(workerCount, (_) => worker()));

    if (cancelToken.isCancelled || handle?.isCanceled == true) {
      final unfinished = songs
          .where(
            (s) =>
                s.downloadState != DownloadState.complete &&
                !finished.contains(s.id),
          )
          .map((s) => s.id)
          .toList();
      await dao.updateSongsDownloadState(
        songs.first.serverId,
        unfinished,
        state: DownloadState.none,
      );
    } else {
      _trimAutoCache(songs.first.serverId).ignore();
      handle?.complete();
    }
  }

  /// Caches all albums and songs for an artist.
  Future<void> cacheArtist(
    String artistId, {
    bool isPinned = true,
    ConfirmDownload? confirm,
  }) async {
    final repo = _ref.read(libraryRepositoryProvider);
    if (repo == null) return;

    var albums = await repo.watchArtistAlbums(artistId).first;
    if (albums.isEmpty) {
      await repo.refreshArtist(artistId);
      albums = await repo.watchArtistAlbums(artistId).first;
    }
    if (albums.isEmpty) return;

    final allSongs = <Song>[];
    for (final album in albums) {
      allSongs.addAll(await _albumTrackList(repo, album.id, album.songCount));
    }
    if (allSongs.isEmpty) return;
    if (isPinned) {
      await _keepAutoCached(allSongs);
      if (!await _hasRoomFor(allSongs, confirm)) return;
    }

    final artist = await repo.watchArtist(artistId).first;
    final dao = _ref.read(libraryDaoProvider);
    final client = _ref.read(subsonicClientProvider);
    if (client != null) {
      _cacheArtistMetadata(
        client,
        dao,
        repo,
        allSongs.first.serverId,
        artistId,
      ).ignore();
    }
    final taskRegistry = _ref.read(taskRegistryProvider.notifier);
    final cancelToken = CancelToken();
    final handle = isPinned
        ? taskRegistry.start(
            kind: TaskKind.audioDownload,
            label: 'Caching "${artist?.name ?? 'Artist'}"',
            serverId: allSongs.first.serverId,
            onCancel: () => cancelToken.cancel(),
          )
        : null;

    final totalBytesKnown = allSongs.fold<int>(
      0,
      (sum, s) => sum + (s.size ?? 0),
    );
    final hasTotalBytes =
        totalBytesKnown > 0 &&
        allSongs.every((s) => s.size != null && s.size! > 0);

    handle?.enumerated(
      items: allSongs.length,
      bytes: hasTotalBytes ? totalBytesKnown : null,
    );

    final unpinnedSongs = allSongs
        .where((s) => s.downloadState != DownloadState.complete)
        .toList();
    if (isPinned && unpinnedSongs.isNotEmpty) {
      await dao.updateSongsDownloadState(
        allSongs.first.serverId,
        unpinnedSongs.map((s) => s.id).toList(),
        state: DownloadState.queued,
      );
    }

    if (NativeDownloader.isSupported && isPinned) {
      await _cacheSongsNative(
        allSongs,
        isPinned: isPinned,
        handle: handle,
        cancelToken: cancelToken,
      );
      return;
    }

    final concurrency = _ref
        .read(audioCacheConfigProvider)
        .downloadConcurrency
        .clamp(1, 16);
    var currentIndex = 0;
    var doneCount = 0;
    var totalBytes = 0;
    var lastProgressUpdate = DateTime.now();

    void updateProgress({bool force = false}) {
      final now = DateTime.now();
      if (force || now.difference(lastProgressUpdate).inMilliseconds >= 100) {
        lastProgressUpdate = now;
        handle?.progress(items: doneCount, bytes: totalBytes);
      }
    }

    // [songs] was read before anything downloaded, so its states can't say what
    // has finished since. A cancel resets only what this set doesn't hold.
    final finished = <String>{};

    Future<void> worker() async {
      while (!cancelToken.isCancelled && handle?.isCanceled != true) {
        final i = currentIndex++;
        if (i >= allSongs.length) break;
        final song = allSongs[i];
        handle?.note(
          'Track ${doneCount + 1}/${allSongs.length}: "${song.title}"',
        );
        final path = await cacheSong(
          song,
          isPinned: isPinned,
          parentHandle: handle,
          cancelToken: cancelToken,
          onProgressDelta: (bytesDelta) {
            totalBytes += bytesDelta;
            updateProgress();
          },
        );
        if (path != null) {
          doneCount++;
          finished.add(song.id);
        }
        updateProgress(force: true);
      }
    }

    final workerCount = concurrency.clamp(1, allSongs.length);
    await Future.wait(List.generate(workerCount, (_) => worker()));

    if (cancelToken.isCancelled || handle?.isCanceled == true) {
      final unfinished = allSongs
          .where(
            (s) =>
                s.downloadState != DownloadState.complete &&
                !finished.contains(s.id),
          )
          .map((s) => s.id)
          .toList();
      await dao.updateSongsDownloadState(
        allSongs.first.serverId,
        unfinished,
        state: DownloadState.none,
      );
    } else {
      _trimAutoCache(allSongs.first.serverId).ignore();
      handle?.complete();
    }
  }

  Future<void> _cacheSongsNative(
    List<Song> songs, {
    required bool isPinned,
    TaskHandle? handle,
    CancelToken? cancelToken,
  }) async {
    final client = _ref.read(subsonicClientProvider);
    final dao = _ref.read(libraryDaoProvider);
    final server = _ref.read(activeServerProvider);
    final repo = _ref.read(libraryRepositoryProvider);
    if (client == null || server == null || songs.isEmpty) return;

    final transcodeParams = TranscodingService.resolveDownloadParameters(
      server: server,
    );
    final serverId = songs.first.serverId;
    final musicDir = await _getMusicDir(serverId, isPinned: isPinned);

    final uncompleted = songs
        .where((s) => s.downloadState != DownloadState.complete)
        .toList();
    if (uncompleted.isEmpty) {
      handle?.complete();
      return;
    }
    // Only these are fetched and counted. Against the whole album, finishing a
    // partly cached one ended at 14 of 15.
    handle?.enumerated(
      items: uncompleted.length,
      bytes: uncompleted.every((s) => (s.size ?? 0) > 0)
          ? uncompleted.fold<int>(0, (sum, s) => sum + s.size!)
          : null,
    );

    if (isPinned) {
      await dao.updateSongsDownloadState(
        serverId,
        uncompleted.map((s) => s.id).toList(),
        state: DownloadState.queued,
      );
    }

    final nativeTasks = <NativeDownloadTask>[];
    for (final song in uncompleted) {
      final ext = transcodeParams.isTranscoded && transcodeParams.format != null
          ? transcodeParams.format!
          : (song.suffix?.isNotEmpty == true ? song.suffix! : 'mp3');
      final destPath = p.join(musicDir.path, '${song.id}.$ext');
      final downloadUri = transcodeParams.isTranscoded
          ? client.getStreamUri(
              song.id,
              maxBitRate: transcodeParams.maxBitRate,
              format: transcodeParams.format,
            )
          : client.getDownloadUri(song.id);

      nativeTasks.add(
        NativeDownloadTask(
          songId: song.id,
          serverId: serverId,
          title: song.title,
          artist: song.artistName,
          downloadUrl: downloadUri.toString(),
          destinationPath: destPath,
          expectedSizeBytes: song.size,
          trustAnyCertificate: acceptsAnyCertificateFor(
            client.server,
            downloadUri,
          ),
        ),
      );
    }

    final concurrency = _ref
        .read(audioCacheConfigProvider)
        .downloadConcurrency
        .clamp(1, 16);

    final songIds = uncompleted.map((s) => s.id).toSet();
    final completedSongIds = <String>{};
    final failedSongIds = <String>{};
    final songBytesMap = <String, int>{};

    final completer = Completer<void>();
    StreamSubscription<NativeDownloadEvent>? sub;
    // Null until this batch is handed to the downloader.
    int? batchId;
    var lastProgressUpdate = DateTime.now();

    void updateHandleProgress({bool force = false}) {
      final now = DateTime.now();
      if (force || now.difference(lastProgressUpdate).inMilliseconds >= 250) {
        lastProgressUpdate = now;
        final totalBatchBytes = songBytesMap.values.fold<int>(
          0,
          (a, b) => a + b,
        );
        handle?.progress(
          items: completedSongIds.length,
          bytes: totalBatchBytes,
        );
      }
    }

    void checkBatchDone() {
      if (completer.isCompleted) return;
      if (completedSongIds.length + failedSongIds.length >= songIds.length) {
        _trimAutoCache(serverId).ignore();
        if (completedSongIds.isNotEmpty || failedSongIds.isEmpty) {
          handle?.complete();
        } else {
          handle?.fail('All tracks in batch failed to download');
        }
        if (!completer.isCompleted) completer.complete();
      }
    }

    sub = NativeDownloader.eventStream.listen((event) {
      switch (event) {
        case NativeTaskStartedEvent():
          if (songIds.contains(event.songId)) {
            handle?.note('Track "${event.title}"');
            dao
                .updateSongDownload(
                  event.serverId,
                  event.songId,
                  state: DownloadState.downloading,
                )
                .ignore();
          }
        case NativeProgressEvent():
          if (songIds.contains(event.songId)) {
            songBytesMap[event.songId] = event.bytesDownloaded;
            updateHandleProgress();
            _ref
                .read(songDownloadProgressProvider.notifier)
                .updateProgress(
                  event.songId,
                  SongDownloadProgress(
                    bytesDownloaded: event.bytesDownloaded,
                    totalBytes: event.totalBytes,
                    speedBytesPerSec: event.speedBytesPerSec,
                  ),
                );
          }
        case NativeTaskCompletedEvent():
          if (songIds.contains(event.songId)) {
            _ref
                .read(songDownloadProgressProvider.notifier)
                .removeSong(event.songId);
            completedSongIds.add(event.songId);
            final file = File(event.localPath);
            final fileSize = file.existsSync() ? file.lengthSync() : 0;
            if (fileSize > 0) {
              songBytesMap[event.songId] = fileSize;
            }
            dao
                .updateSongDownload(
                  event.serverId,
                  event.songId,
                  localPath: event.localPath,
                  state: DownloadState.complete,
                )
                .ignore();
            final matchingSong = songs
                .where((s) => s.id == event.songId)
                .firstOrNull;
            if (matchingSong != null) {
              _cacheSongHierarchyMetadata(
                client: client,
                dao: dao,
                repo: repo,
                serverId: event.serverId,
                song: matchingSong,
              ).ignore();
            }
            updateHandleProgress(force: true);
            checkBatchDone();
          }
        case NativeTaskFailedEvent():
          if (songIds.contains(event.songId)) {
            _ref
                .read(songDownloadProgressProvider.notifier)
                .removeSong(event.songId);
            failedSongIds.add(event.songId);
            dao
                .updateSongDownload(
                  event.serverId,
                  event.songId,
                  localPath: null,
                  state: DownloadState.error,
                )
                .ignore();
            handle?.itemFailed(1);
            checkBatchDone();
          }
        case NativeTaskCanceledEvent():
          if (songIds.contains(event.songId)) {
            _ref
                .read(songDownloadProgressProvider.notifier)
                .removeSong(event.songId);
            failedSongIds.add(event.songId);
            dao
                .updateSongDownload(
                  serverId,
                  event.songId,
                  localPath: null,
                  state: DownloadState.none,
                )
                .ignore();
            checkBatchDone();
          }
        case NativeQueueCompletedEvent():
          // The queue emptied before this batch was in it. Ending here too
          // dropped an album queued as another finished.
          if (batchId == null || event.lastBatchId < batchId) return;
          if (completer.isCompleted) return;
          _ref.read(songDownloadProgressProvider.notifier).clear();
          // Anything still unaccounted for had its own event lost, so the file
          // decides.
          for (final task in nativeTasks) {
            if (completedSongIds.contains(task.songId) ||
                failedSongIds.contains(task.songId)) {
              continue;
            }
            final file = File(task.destinationPath);
            final stored = file.existsSync() && file.lengthSync() > 0;
            (stored ? completedSongIds : failedSongIds).add(task.songId);
            dao
                .updateSongDownload(
                  serverId,
                  task.songId,
                  localPath: stored ? task.destinationPath : null,
                  state: stored ? DownloadState.complete : DownloadState.error,
                )
                .ignore();
            if (!stored) handle?.itemFailed(1);
          }
          updateHandleProgress(force: true);
          checkBatchDone();
        case NativeCanceledEvent():
          _ref.read(songDownloadProgressProvider.notifier).clear();
          // Canceled from the notification: end the task too, or Downloads
          // shows it running forever.
          if (handle != null) {
            _ref.read(taskRegistryProvider.notifier).cancel(handle.id);
          }
          if (!completer.isCompleted) completer.complete();
      }
    });

    cancelToken?.whenCancel.then((_) {
      _ref.read(songDownloadProgressProvider.notifier).clear();
      final remainingIds = songIds
          .difference(completedSongIds)
          .difference(failedSongIds)
          .toList();
      if (remainingIds.isNotEmpty) {
        NativeDownloader.cancelSongs(remainingIds);
        dao
            .updateSongsDownloadState(
              serverId,
              remainingIds,
              state: DownloadState.none,
            )
            .ignore();
      }
      if (!completer.isCompleted) completer.complete();
    });

    await NativeDownloader.requestNotificationPermission();
    batchId = NativeDownloader.newBatchId();
    final started = await NativeDownloader.startDownload(
      tasks: nativeTasks,
      batchId: batchId,
      concurrency: concurrency,
    );
    if (started) {
      await completer.future;
    } else {
      handle?.fail('Failed to start native download service');
    }
    await sub.cancel();

    final remainingUnfinished = songIds
        .difference(completedSongIds)
        .difference(failedSongIds)
        .toList();
    if (remainingUnfinished.isNotEmpty) {
      await dao.updateSongsDownloadState(
        serverId,
        remainingUnfinished,
        state: DownloadState.none,
      );
    }
  }

  bool _isResuming = false;

  /// Songs this process is caching while they stream. Only pinned downloads
  /// are resumed; these are recorded as downloading too, so resuming has to
  /// tell them apart.
  @visibleForTesting
  final Set<String> autoCaching = {};

  /// Whether [song]'s row was left by an auto-cache: marked downloading with
  /// its file in the rolling cache under [rollingDir], not the offline folder.
  @visibleForTesting
  static bool isAutoCacheRow(Song song, String rollingDir) =>
      song.downloadState == DownloadState.downloading &&
      song.localPath != null &&
      p.isWithin(rollingDir, song.localPath!);

  /// Automatically resumes any pending or interrupted downloads from the database.
  Future<void> resumePendingDownloads() async {
    if (_isResuming) return;
    _isResuming = true;
    try {
      // Download URLs are built from the client, so wait for launch's choice
      // of address and use the client built on it (#170).
      await _ref.read(subsonicClientProvider)?.whenTargetChosen();
      final server = _ref.read(activeServerProvider);
      final dao = _ref.read(libraryDaoProvider);
      final client = _ref.read(subsonicClientProvider);
      if (server == null || client == null) return;

      final activeTasks = _ref.read(activeTasksProvider);
      if (activeTasks.any((t) => t.kind == TaskKind.audioDownload)) return;

      final activeSongs = await dao.watchActiveDownloadSongs(server.id).first;
      if (activeSongs.isEmpty) return;

      final uncompleted = activeSongs
          .where((s) => s.downloadState != DownloadState.complete)
          .toList();

      // An auto-cache runs in-process and is never resumed. Resuming one
      // pinned turned a track that had merely streamed into a download, both
      // when the app returned to the foreground mid-cache and after a process
      // died with one unfinished. One this process is still running is left
      // alone; an abandoned one is cleared, and playing the track caches it
      // again.
      final rolling = (await _getMusicDir(server.id, isPinned: false)).path;
      final autoCacheIds = <String>{};
      for (final song in uncompleted) {
        if (!isAutoCacheRow(song, rolling)) continue;
        autoCacheIds.add(song.id);
        if (autoCaching.contains(song.id)) continue;
        await dao.updateSongDownload(
          server.id,
          song.id,
          state: DownloadState.none,
        );
        final partial = File('${song.localPath}.tmp');
        try {
          if (partial.existsSync()) partial.deleteSync();
        } catch (_) {}
      }
      uncompleted.removeWhere((s) => autoCacheIds.contains(s.id));
      if (uncompleted.isEmpty) return;

      AppLogger.i(
        'AudioCache',
        'Resuming ${uncompleted.length} pending downloads',
      );
      final taskRegistry = _ref.read(taskRegistryProvider.notifier);
      final cancelToken = CancelToken();
      final handle = taskRegistry.start(
        kind: TaskKind.audioDownload,
        label: 'Downloading ${uncompleted.length} queued tracks',
        serverId: server.id,
        onCancel: () => cancelToken.cancel(),
      );

      final totalBytesKnown = uncompleted.fold<int>(
        0,
        (sum, s) => sum + (s.size ?? 0),
      );
      final hasTotalBytes =
          totalBytesKnown > 0 &&
          uncompleted.every((s) => s.size != null && s.size! > 0);
      handle.enumerated(
        items: uncompleted.length,
        bytes: hasTotalBytes ? totalBytesKnown : null,
      );

      if (NativeDownloader.isSupported) {
        await _cacheSongsNative(
          uncompleted,
          isPinned: true,
          handle: handle,
          cancelToken: cancelToken,
        );
      } else {
        for (final song in uncompleted) {
          if (cancelToken.isCancelled || handle.isCanceled) break;
          await cacheSong(
            song,
            isPinned: true,
            parentHandle: handle,
            cancelToken: cancelToken,
          );
        }
        handle.complete();
      }
    } finally {
      _isResuming = false;
    }
  }

  /// Removes a song from offline cache.
  Future<void> removeCachedSong(String songId) async {
    final dao = _ref.read(libraryDaoProvider);
    final server = _ref.read(activeServerProvider);
    if (server == null) return;

    final song = await dao.watchSong(server.id, songId).first;
    if (song?.localPath != null) {
      final file = File(song!.localPath!);
      if (file.existsSync()) {
        try {
          file.deleteSync();
        } catch (_) {}
      }
    }
    // A download kept from the auto-cache can still have its original, which
    // would bring the track straight back.
    final original = findCachedSongPathSync(server.id, songId, song?.suffix);
    if (original != null) {
      try {
        File(original).deleteSync();
      } catch (_) {}
    }

    final lyricsDir = await _getLyricsDir(server.id);
    final lrcFile = File(p.join(lyricsDir.path, '$songId.lrc'));
    if (lrcFile.existsSync()) {
      try {
        lrcFile.deleteSync();
      } catch (_) {}
    }

    await dao.updateSongDownload(
      server.id,
      songId,
      localPath: null,
      state: DownloadState.none,
    );
  }

  /// Removes all songs belonging to an album from cache.
  Future<void> removeCachedAlbum(String albumId) async {
    final repo = _ref.read(libraryRepositoryProvider);
    if (repo == null) return;

    final songs = await repo.watchAlbumSongs(albumId).first;
    for (final song in songs) {
      await removeCachedSong(song.id);
    }
  }

  /// Removes a playlist's tracks from cache.
  Future<void> removeCachedPlaylist(String playlistId) async {
    final repo = _ref.read(libraryRepositoryProvider);
    if (repo == null) return;

    final songs = await repo.watchPlaylistSongs(playlistId).first;
    for (final id in {for (final song in songs) song.id}) {
      await removeCachedSong(id);
    }
  }

  /// Removes all songs by an artist from cache.
  Future<void> removeCachedArtist(String artistId) async {
    final repo = _ref.read(libraryRepositoryProvider);
    if (repo == null) return;

    final albums = await repo.watchArtistAlbums(artistId).first;
    for (final album in albums) {
      await removeCachedAlbum(album.id);
    }
  }

  /// Purges audio cache files.
  Future<void> clearAudioCache({bool keepPinned = false}) async {
    final server = _ref.read(activeServerProvider);
    final dao = _ref.read(libraryDaoProvider);
    if (server == null) return;

    final base = await _getBaseDir();
    final rollingDir = Directory(
      p.join(base.path, 'music', 'rolling', server.id),
    );
    if (rollingDir.existsSync()) {
      try {
        rollingDir.deleteSync(recursive: true);
      } catch (_) {}
    }

    if (!keepPinned) {
      final offlineDir = Directory(
        p.join(base.path, 'music', 'offline', server.id),
      );
      if (offlineDir.existsSync()) {
        try {
          offlineDir.deleteSync(recursive: true);
        } catch (_) {}
      }
      await dao.clearAllSongDownloads(server.id);
    }
  }

  /// Purges metadata and artwork caches.
  Future<void> clearMetadataAndArtworkCache() async {
    await ArtCache.instance.emptyCache();
  }

  /// Purges cached lyrics for [serverId].
  Future<void> clearLyricsCache(String serverId) async {
    final base = await _getBaseDir();
    final dir = Directory(p.join(base.path, 'lyrics', serverId));
    if (dir.existsSync()) {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  /// Sweeps and removes cached audio and lyrics files that have no corresponding
  /// song in the local database for [serverId].
  Future<OrphanCleanupResult> cleanupOrphanedFiles(String serverId) async {
    final dao = _ref.read(libraryDaoProvider);
    final validSongIds = await dao.getAllSongIds(serverId);
    if (validSongIds.isEmpty) {
      // If the database has 0 songs indexed for this server, do not prune to avoid
      // deleting offline music before metadata is synchronized.
      return const OrphanCleanupResult(filesDeleted: 0, bytesFreed: 0);
    }

    final base = await _getBaseDir();
    var filesDeleted = 0;
    var bytesFreed = 0;

    final dirsToCheck = [
      Directory(p.join(base.path, 'music', 'offline', serverId)),
      Directory(p.join(base.path, 'music', 'rolling', serverId)),
      Directory(p.join(base.path, 'music', 'cache', serverId)),
    ];

    for (final dir in dirsToCheck) {
      if (!dir.existsSync()) continue;
      try {
        for (final entity in dir.listSync()) {
          if (entity is File && !entity.path.endsWith('.tmp')) {
            final songId = p.basenameWithoutExtension(entity.path);
            if (!validSongIds.contains(songId)) {
              final len = entity.lengthSync();
              try {
                entity.deleteSync();
                filesDeleted++;
                bytesFreed += len;
                // Also clean up matching lyrics if present
                final lyricsDir = Directory(
                  p.join(base.path, 'lyrics', serverId),
                );
                final lrcFile = File(p.join(lyricsDir.path, '$songId.lrc'));
                if (lrcFile.existsSync()) {
                  final lrcLen = lrcFile.lengthSync();
                  lrcFile.deleteSync();
                  filesDeleted++;
                  bytesFreed += lrcLen;
                }
              } catch (e) {
                AppLogger.w(
                  'Cache',
                  'Failed to remove orphaned file ${entity.path}: $e',
                );
              }
            }
          }
        }
      } catch (e) {
        AppLogger.w('Cache', 'Error scanning directory ${dir.path}: $e');
      }
    }

    // Also scan lyrics directory for orphaned .lrc files
    final lyricsDir = Directory(p.join(base.path, 'lyrics', serverId));
    if (lyricsDir.existsSync()) {
      try {
        for (final entity in lyricsDir.listSync()) {
          if (entity is File && entity.path.endsWith('.lrc')) {
            final songId = p.basenameWithoutExtension(entity.path);
            if (!validSongIds.contains(songId)) {
              final len = entity.lengthSync();
              try {
                entity.deleteSync();
                filesDeleted++;
                bytesFreed += len;
              } catch (_) {}
            }
          }
        }
      } catch (_) {}
    }

    return OrphanCleanupResult(
      filesDeleted: filesDeleted,
      bytesFreed: bytesFreed,
    );
  }

  /// Completely resets all cached audio, lyrics, artwork, and local database entries
  /// for [serverId].
  Future<void> resetServerData(String serverId) async {
    final dao = _ref.read(libraryDaoProvider);
    final base = await _getBaseDir();

    // 1. Delete on-disk audio directories for this server
    for (final sub in ['offline', 'rolling', 'cache']) {
      final dir = Directory(p.join(base.path, 'music', sub, serverId));
      if (dir.existsSync()) {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      }
    }

    // 2. Delete lyrics directory
    await clearLyricsCache(serverId);

    // 3. Clear artwork cache
    try {
      await ArtCache.instance.emptyCache();
    } catch (_) {}

    // 4. Wipe all local database entries for this server
    await dao.clearServerLibrary(serverId);
  }

  /// Returns total audio cache size in bytes.
  Future<int> getAudioCacheBytes() async {
    final base = await _getBaseDir();
    if (!base.existsSync()) return 0;
    return _calculateDirSize(base);
  }

  /// Returns rolling cache size in bytes.
  Future<int> getRollingCacheBytes() async {
    final server = _ref.read(activeServerProvider);
    if (server == null) return 0;
    final base = await _getBaseDir();
    final dir = Directory(p.join(base.path, 'music', 'rolling', server.id));
    if (!dir.existsSync()) return 0;
    return _calculateDirSize(dir);
  }

  /// Returns pinned offline cache size in bytes.
  Future<int> getOfflinePinnedBytes() async {
    final server = _ref.read(activeServerProvider);
    if (server == null) return 0;
    final base = await _getBaseDir();
    final dir = Directory(p.join(base.path, 'music', 'offline', server.id));
    if (!dir.existsSync()) return 0;
    return _calculateDirSize(dir);
  }

  int _calculateDirSize(Directory dir) {
    var total = 0;
    try {
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is File) {
          total += entity.lengthSync();
        }
      }
    } catch (_) {}
    return total;
  }

  /// Deletes auto-cached tracks, the longest unplayed first, until they are
  /// within the size limit, [targetBytesToFree] has been freed and the device
  /// keeps its reserve of free space.
  ///
  /// Only ever the rolling cache. What someone chose to download is theirs to
  /// remove: the limit used to cover both, and caching an album past it quietly
  /// deleted the oldest downloads one track at a time.
  Future<void> _trimAutoCache(
    String serverId, {
    int targetBytesToFree = 0,
  }) async {
    final limitMb = _ref.read(audioCacheConfigProvider).rollingCacheLimitMb;
    final maxBytes = limitMb > 0 ? limitMb * 1024 * 1024 : 0;

    final base = await _getBaseDir();
    final rollingDir = Directory(
      p.join(base.path, 'music', 'rolling', serverId),
    );
    if (!rollingDir.existsSync()) return;

    final tracks = <({File file, DateTime playedAt, int size})>[];
    for (final entity in rollingDir.listSync()) {
      if (entity is! File || entity.path.endsWith('.tmp')) continue;
      final stat = entity.statSync();
      tracks.add((file: entity, playedAt: stat.modified, size: stat.size));
    }
    tracks.sort((a, b) => a.playedAt.compareTo(b.playedAt));

    var total = tracks.fold<int>(0, (sum, t) => sum + t.size);
    var freed = 0;
    for (final track in tracks) {
      final overLimit = maxBytes > 0 && total > maxBytes;
      if (!overLimit &&
          freed >= targetBytesToFree &&
          StorageManager.isDiskSpaceSafe(base.path)) {
        break;
      }

      final songId = p.basenameWithoutExtension(track.file.path);
      try {
        track.file.deleteSync();
      } catch (_) {
        continue;
      }
      total -= track.size;
      freed += track.size;

      // Downloaded since it was auto-cached: the download stays.
      final download = findCachedSongPathSync(serverId, songId);
      if (download == null) {
        final lyricsDir = await _getLyricsDir(serverId);
        final lrcFile = File(p.join(lyricsDir.path, '$songId.lrc'));
        try {
          if (lrcFile.existsSync()) lrcFile.deleteSync();
        } catch (_) {}
      }
      await _ref
          .read(libraryDaoProvider)
          .updateSongDownload(
            serverId,
            songId,
            localPath: download,
            state: download == null
                ? DownloadState.none
                : DownloadState.complete,
          );
    }
  }

  /// Free and total space where [path] is. Replaced in tests.
  @visibleForTesting
  static DiskSpaceInfo? Function(String path) diskSpaceOf =
      StorageManager.getDiskSpace;

  /// Space on the volume the cache is on, or null when it cannot be read.
  Future<DiskSpaceInfo?> getDiskSpace() async =>
      diskSpaceOf((await _getBaseDir()).path);

  /// How full someone has already agreed to let the device get.
  double _acceptedFraction = 0;

  /// Whether [songs] may be downloaded: they have to fit, and [confirm] is
  /// asked when they would leave the device nearly full.
  Future<bool> _hasRoomFor(List<Song> songs, ConfirmDownload? confirm) async {
    final missing = songs
        .where((s) => s.downloadState != DownloadState.complete)
        .toList();
    if (missing.isEmpty) return true;
    final serverId = missing.first.serverId;
    final server = _ref.read(activeServerProvider);
    final quality = server == null
        ? const TranscodeParameters.original()
        : TranscodingService.resolveDownloadParameters(server: server);

    final ids = {for (final song in missing) song.id};
    final waiting = await _ref
        .read(libraryDaoProvider)
        .watchActiveDownloadSongs(serverId)
        .first;

    Future<DownloadSpace?> measure() async {
      final disk = await getDiskSpace();
      if (disk == null) return null;
      return DownloadSpace(
        neededBytes: missing.fold(0, (sum, s) => sum + _sizeOf(s, quality)),
        waitingBytes: waiting
            .where((s) => !ids.contains(s.id))
            .fold(0, (sum, s) => sum + _sizeOf(s, quality)),
        disk: disk,
      );
    }

    DownloadSpace? space;
    try {
      space = await measure();
      // Music that was merely streamed gives way to music asked for, when
      // that is enough to make it fit.
      if (space != null &&
          !space.fits &&
          await getRollingCacheBytes() >= space.shortfallBytes) {
        await _trimAutoCache(serverId, targetBytesToFree: space.shortfallBytes);
        space = await measure();
      }
    } catch (e) {
      AppLogger.w('AudioCache', 'Could not check free space: $e');
    }
    // Unknown is not full: let the download try.
    if (space == null) return true;

    // Having agreed once, don't ask again for every track of the same size.
    final agreed = space.usedFractionAfter <= _acceptedFraction + 0.01;
    if (space.fits && (!space.isTight || agreed)) return true;

    AppLogger.i(
      'AudioCache',
      'Download of ${space.neededBytes} bytes would leave storage '
          '${(space.usedFractionAfter * 100).toStringAsFixed(1)}% full'
          '${space.fits ? '' : ', and does not fit'}',
    );
    final confirmed = await confirm?.call(space) ?? space.fits;
    if (!confirmed || !space.fits) return false;
    _acceptedFraction = space.usedFractionAfter;
    return true;
  }

  /// What [song] takes up once downloaded at [quality].
  static int _sizeOf(Song song, TranscodeParameters quality) {
    final original = song.size ?? 10 * 1024 * 1024;
    final bitRate = quality.maxBitRate;
    if (bitRate == null || song.duration <= 0) return original;
    final transcoded = bitRate * 1000 ~/ 8 * song.duration;
    return transcoded < original ? transcoded : original;
  }

  /// Moves any of [songs] that were auto-cached in among the downloads, now
  /// that someone has asked to keep them.
  ///
  /// Copied, with the original left for [_dropKeptAutoCaches] at the next
  /// launch: the player may have the original queued up.
  Future<void> _keepAutoCached(List<Song> songs) async {
    final dao = _ref.read(libraryDaoProvider);
    for (final song in songs) {
      final path = song.localPath;
      if (song.downloadState != DownloadState.complete || path == null) {
        continue;
      }
      final rolling = await _getMusicDir(song.serverId, isPinned: false);
      if (!p.isWithin(rolling.path, path)) continue;
      try {
        final offline = await _getMusicDir(song.serverId, isPinned: true);
        final kept = p.join(offline.path, p.basename(path));
        final partial = await File(path).copy('$kept.tmp');
        await partial.rename(kept);
        await dao.updateSongDownload(
          song.serverId,
          song.id,
          localPath: kept,
          state: DownloadState.complete,
        );
      } catch (e) {
        AppLogger.w('AudioCache', 'Could not keep ${song.id}: $e');
      }
    }
  }

  /// Deletes auto-cached files that [_keepAutoCached] copied.
  Future<void> _dropKeptAutoCaches(String serverId) async {
    final rolling = await _getMusicDir(serverId, isPinned: false);
    final offline = await _getMusicDir(serverId, isPinned: true);
    for (final entity in rolling.listSync()) {
      if (entity is! File) continue;
      final kept = File(p.join(offline.path, p.basename(entity.path)));
      try {
        if (kept.existsSync() && kept.lengthSync() == entity.lengthSync()) {
          entity.deleteSync();
        }
      } catch (_) {}
    }
  }

  /// Switches the storage location for audio caching, with optional data migration.
  Future<bool> switchStorageLocation(
    StorageVolume targetVolume, {
    required bool migrateData,
    void Function(double fraction, String status)? onProgress,
  }) async {
    final oldBasePath =
        _cachedBasePath ?? (await StorageManager.resolveActiveCacheBasePath());
    final newBasePath = targetVolume.path;

    if (p.equals(oldBasePath, newBasePath)) return true;

    if (migrateData) {
      final success = await StorageManager.migrateCacheDirectory(
        sourcePath: oldBasePath,
        targetPath: newBasePath,
        onProgress: onProgress,
      );
      if (!success) return false;

      // Update SQLite local paths
      await _ref
          .read(libraryDaoProvider)
          .migrateLocalPaths(oldBasePath, newBasePath);
    }

    _cachedBasePath = newBasePath;
    _missingVolumePath = null;
    await _ref
        .read(audioCacheConfigProvider.notifier)
        .setStorageLocation(targetVolume.id, newBasePath);

    // Only now that the new location is recorded is the old copy disposable.
    try {
      final oldDir = Directory(oldBasePath);
      if (await oldDir.exists()) {
        await oldDir.delete(recursive: true);
      }
    } catch (_) {}

    return true;
  }

  /// Resolves local cached lyrics if available.
  Future<String?> getCachedLyricsString(String songId) async {
    final server = _ref.read(activeServerProvider);
    if (server == null) return null;
    final lyricsDir = await _getLyricsDir(server.id);
    final lrcFile = File(p.join(lyricsDir.path, '$songId.lrc'));
    if (lrcFile.existsSync()) {
      try {
        return await lrcFile.readAsString();
      } catch (_) {}
    }
    return null;
  }
}

class AudioCacheSummary {
  final int cachedSongCount;
  final int audioBytes;

  /// The volume the audio is on, or null when it cannot be read.
  final DiskSpaceInfo? disk;

  const AudioCacheSummary({
    this.cachedSongCount = 0,
    this.audioBytes = 0,
    this.disk,
  });
}

final audioCacheSummaryProvider =
    FutureProvider.family<AudioCacheSummary, String>((ref, serverId) async {
      final service = ref.watch(audioCacheServiceProvider);
      final dao = ref.watch(libraryDaoProvider);
      final songs = await dao.getDownloadedSongs(serverId);
      final bytes = await service.getAudioCacheBytes();
      return AudioCacheSummary(
        cachedSongCount: songs.length,
        audioBytes: bytes,
        disk: await service.getDiskSpace(),
      );
    });
