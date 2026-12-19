import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flax/core/logging/app_logger.dart';

/// Tracks whether the previously configured external storage volume was missing/unmounted
/// and fell back to internal storage.
final missingStorageWarningProvider = StateProvider<String?>((ref) => null);

/// Information about free and total space on a storage volume.
class DiskSpaceInfo {
  final int totalBytes;
  final int availableBytes;

  const DiskSpaceInfo({required this.totalBytes, required this.availableBytes});

  double get freeFraction =>
      totalBytes > 0 ? (availableBytes / totalBytes).clamp(0.0, 1.0) : 1.0;

  @override
  String toString() =>
      'DiskSpaceInfo(total: $totalBytes, available: $availableBytes)';
}

/// What a download would do to the storage it goes to.
class DownloadSpace {
  const DownloadSpace({
    required this.neededBytes,
    required this.disk,
    this.waitingBytes = 0,
  });

  /// How full a download may leave the device before flax asks first.
  static const double askAboveFraction = 0.90;

  final int neededBytes;

  /// Downloads already queued, whose space is spoken for but still reads as
  /// free.
  final int waitingBytes;
  final DiskSpaceInfo disk;

  /// How full the device would be once everything has downloaded.
  double get usedFractionAfter {
    if (disk.totalBytes <= 0) return 0;
    final used = disk.totalBytes - disk.availableBytes;
    return (used + waitingBytes + neededBytes) / disk.totalBytes;
  }

  /// What this download may use: free space, less what is spoken for and the
  /// reserve the device keeps.
  int get usableBytes {
    final usable =
        disk.availableBytes -
        waitingBytes -
        StorageManager.safetyBufferFor(disk);
    return usable > 0 ? usable : 0;
  }

  int get shortfallBytes => neededBytes - usableBytes;
  bool get fits => shortfallBytes <= 0;
  bool get isTight => usedFractionAfter > askAboveFraction;
}

/// Represents a detected storage volume (e.g. Internal Storage, SD Card).
class StorageVolume {
  final String id;
  final String label;
  final String path;
  final bool isRemovable;
  final int totalBytes;
  final int availableBytes;

  const StorageVolume({
    required this.id,
    required this.label,
    required this.path,
    required this.isRemovable,
    this.totalBytes = 0,
    this.availableBytes = 0,
  });

  StorageVolume copyWith({
    String? id,
    String? label,
    String? path,
    bool? isRemovable,
    int? totalBytes,
    int? availableBytes,
  }) {
    return StorageVolume(
      id: id ?? this.id,
      label: label ?? this.label,
      path: path ?? this.path,
      isRemovable: isRemovable ?? this.isRemovable,
      totalBytes: totalBytes ?? this.totalBytes,
      availableBytes: availableBytes ?? this.availableBytes,
    );
  }
}

/// Service managing disk space queries, mobile storage devices, and cache migration.
class StorageManager {
  static const prefStoragePathKey = 'flax_audio_cache_custom_path';
  static const prefStorageVolumeIdKey = 'flax_audio_cache_volume_id';

  /// Minimum safety headroom in bytes to prevent host disk exhaustion (1.5 GB).
  static const int minSafetyBufferBytes = 1536 * 1024 * 1024;

  /// Minimum safety headroom ratio (10% of total volume space).
  static const double minSafetyBufferRatio = 0.10;

  /// Queries the available and total disk space for the volume containing [path].
  static DiskSpaceInfo? getDiskSpace(String path) {
    try {
      final dir = Directory(path);
      if (!dir.existsSync()) {
        final parent = dir.parent;
        if (parent.existsSync()) {
          return getDiskSpace(parent.path);
        }
      }

      if (Platform.isMacOS || Platform.isIOS) {
        final lib = DynamicLibrary.process();
        final statvfsFunc = lib
            .lookupFunction<
              Int32 Function(Pointer<Utf8>, Pointer<Uint8>),
              int Function(Pointer<Utf8>, Pointer<Uint8>)
            >('statvfs');

        final pathPtr = path.toNativeUtf8();
        final ptr = calloc<Uint8>(512);
        try {
          final res = statvfsFunc(pathPtr, ptr);
          if (res == 0) {
            final u64 = ptr.cast<Uint64>().asTypedList(2);
            final u32 = (ptr + 16).cast<Uint32>().asTypedList(3);
            final bsize = u64[0];
            final frsize = u64[1] > 0 ? u64[1] : bsize;
            final blocks = u32[0];
            final bavail = u32[2];
            final total = blocks * frsize;
            final avail = bavail * frsize;
            return DiskSpaceInfo(totalBytes: total, availableBytes: avail);
          }
        } finally {
          calloc.free(pathPtr);
          calloc.free(ptr);
        }
      } else if (Platform.isLinux || Platform.isAndroid) {
        DynamicLibrary lib;
        try {
          lib = DynamicLibrary.process();
        } catch (_) {
          try {
            lib = DynamicLibrary.open('libc.so.6');
          } catch (_) {
            lib = DynamicLibrary.open('libc.so');
          }
        }
        final statvfsFunc = lib
            .lookupFunction<
              Int32 Function(Pointer<Utf8>, Pointer<Uint8>),
              int Function(Pointer<Utf8>, Pointer<Uint8>)
            >('statvfs');

        final pathPtr = path.toNativeUtf8();
        final ptr = calloc<Uint8>(512);
        try {
          final res = statvfsFunc(pathPtr, ptr);
          if (res == 0) {
            final u64 = ptr.cast<Uint64>().asTypedList(5);
            final bsize = u64[0];
            final frsize = u64[1] > 0 ? u64[1] : bsize;
            final blocks = u64[2];
            final bavail = u64[4];
            final total = blocks * frsize;
            final avail = bavail * frsize;
            return DiskSpaceInfo(totalBytes: total, availableBytes: avail);
          }
        } finally {
          calloc.free(pathPtr);
          calloc.free(ptr);
        }
      }
    } catch (e) {
      AppLogger.w('Storage', 'Failed to query disk space for $path: $e');
    }
    return null;
  }

  /// The free space always left on a volume: [minSafetyBufferRatio] of it, up
  /// to [minSafetyBufferBytes].
  static int safetyBufferFor(DiskSpaceInfo info) {
    final proportional = (info.totalBytes * minSafetyBufferRatio).round();
    return proportional > minSafetyBufferBytes
        ? minSafetyBufferBytes
        : proportional;
  }

  /// Checks whether writing [additionalBytes] would violate the minimum disk safety buffer.
  static bool isDiskSpaceSafe(String path, {int additionalBytes = 0}) {
    final info = getDiskSpace(path);
    if (info == null) return true; // Fail-open if unsupported

    final projectedAvailable = info.availableBytes - additionalBytes;
    return projectedAvailable >= safetyBufferFor(info);
  }

  /// Discovers all available storage volumes for caching.
  /// On Android, enumerates internal files and secondary SD cards.
  static Future<List<StorageVolume>> getAvailableStorageVolumes() async {
    final volumes = <StorageVolume>[];

    // 1. Standard App Support Directory (Internal)
    try {
      final appDir = await getApplicationSupportDirectory();
      final internalAudioCache = p.join(appDir.path, 'audio_cache');
      final diskInfo = getDiskSpace(appDir.path);
      volumes.add(
        StorageVolume(
          id: 'internal_app',
          label: 'Internal App Storage',
          path: internalAudioCache,
          isRemovable: false,
          totalBytes: diskInfo?.totalBytes ?? 0,
          availableBytes: diskInfo?.availableBytes ?? 0,
        ),
      );
    } catch (_) {}

    // 2. Android External / Removable Storage Directories
    if (Platform.isAndroid) {
      try {
        final externalDirs = await getExternalStorageDirectories(
          type: StorageDirectory.music,
        );
        if (externalDirs != null) {
          for (var i = 0; i < externalDirs.length; i++) {
            final dir = externalDirs[i];
            final audioCachePath = p.join(dir.path, 'flax_cache');
            final diskInfo = getDiskSpace(dir.path);
            final isPrimary = i == 0;
            final isRemovable =
                !isPrimary ||
                (dir.path.contains('/storage/') &&
                    !dir.path.contains('/emulated/'));

            // Extract a clean label (e.g. "SanDisk SD Card" or volume UUID)
            String label;
            if (isPrimary && dir.path.contains('/emulated/0')) {
              label = 'Primary Shared Storage';
            } else {
              final segments = p.split(dir.path);
              final storageIdx = segments.indexOf('storage');
              final volumeUuid =
                  (storageIdx != -1 && segments.length > storageIdx + 1)
                  ? segments[storageIdx + 1]
                  : 'SD Card ${i > 0 ? i : ""}';
              label = 'SD Card ($volumeUuid)';
            }

            volumes.add(
              StorageVolume(
                id: 'external_$i',
                label: label,
                path: audioCachePath,
                isRemovable: isRemovable,
                totalBytes: diskInfo?.totalBytes ?? 0,
                availableBytes: diskInfo?.availableBytes ?? 0,
              ),
            );
          }
        }
      } catch (e) {
        AppLogger.w(
          'Storage',
          'Error discovering external storage directories: $e',
        );
      }
    }

    return volumes;
  }

  /// Determines the active base path for the audio cache.
  /// How long a configured cache location gets to answer before it is treated
  /// as missing.
  ///
  /// A network share that has dropped off can hold a filesystem call for a
  /// long time — indefinitely on a hard NFS mount. This check used to be a
  /// synchronous existsSync(), which held the UI isolate before the first frame
  /// for as long as the share took. Asynchronous calls run on the I/O pool, so
  /// the wait can be abandoned even when the call itself cannot.
  static const volumeCheckTimeout = Duration(seconds: 3);

  static Future<String> resolveActiveCacheBasePath({
    void Function(String missingPath)? onMissingVolume,
    @visibleForTesting Future<bool> Function(Directory dir)? isUsable,
    @visibleForTesting Duration timeout = volumeCheckTimeout,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final customPath = prefs.getString(prefStoragePathKey);
      if (customPath != null && customPath.isNotEmpty) {
        final available = await (isUsable ?? _isUsable)(
          Directory(customPath),
        ).timeout(timeout, onTimeout: () => false);
        if (available) return customPath;
        onMissingVolume?.call(customPath);
      }
    } catch (_) {}

    // Default fallback: internal app support directory
    final appDir = await getApplicationSupportDirectory();
    return p.join(appDir.path, 'audio_cache');
  }

  static Future<bool> _isUsable(Directory dir) async =>
      await dir.exists() || await _canCreateDir(dir);

  static Future<bool> _canCreateDir(Directory dir) async {
    try {
      await dir.create(recursive: true);
      final testFile = File(p.join(dir.path, '.flax_write_test'));
      await testFile.writeAsString('ok');
      await testFile.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Copies all cache files from [sourcePath] to [targetPath], leaving the
  /// source untouched.
  ///
  /// The caller deletes the source only once the new location is recorded, so
  /// a migration cut short — the app killed, the card pulled — loses nothing:
  /// the old location is still complete and still the one in use. Moving the
  /// files one by one instead once stranded every file moved before the
  /// interruption on a location flax no longer looked at.
  ///
  /// Every copy is asynchronous. Synchronous copies held the UI isolate for
  /// the whole migration, which froze the progress dialog for minutes on a
  /// slow SD card, long enough for Android to report flax as not responding.
  /// Each file is written under a `.part` name and renamed when complete, so a
  /// file at its real name in the target is never a partial copy.
  static Future<bool> migrateCacheDirectory({
    required String sourcePath,
    required String targetPath,
    void Function(double fraction, String status)? onProgress,
  }) async {
    final sourceDir = Directory(sourcePath);
    if (!await sourceDir.exists()) return true;

    try {
      final allFiles = <File>[];
      var totalBytes = 0;
      await for (final entity in sourceDir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) {
          allFiles.add(entity);
          totalBytes += await entity.length();
        }
      }

      await Directory(targetPath).create(recursive: true);
      if (!isDiskSpaceSafe(targetPath, additionalBytes: totalBytes)) {
        AppLogger.w(
          'Storage',
          'Not enough space at $targetPath for $totalBytes bytes of cache',
        );
        return false;
      }

      final total = allFiles.length;
      var copied = 0;

      for (final file in allFiles) {
        final relPath = p.relative(file.path, from: sourcePath);
        final destPath = p.join(targetPath, relPath);
        await Directory(p.dirname(destPath)).create(recursive: true);

        final partial = await file.copy('$destPath.part');
        await partial.rename(destPath);

        copied++;
        onProgress?.call(
          total > 0 ? copied / total : 1.0,
          'Migrating track $copied of $total...',
        );
      }

      return true;
    } catch (e) {
      AppLogger.e('Storage', 'Cache migration failed: $e', error: e);
      return false;
    }
  }
}
