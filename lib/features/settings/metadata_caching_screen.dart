import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:flax/core/providers/library_provider.dart';
import 'package:flax/core/providers/server_provider.dart';
import 'package:flax/core/tasks/task.dart';
import 'package:flax/core/tasks/task_registry.dart';
import 'package:flax/domain/enums.dart';
import 'package:flax/domain/models/models.dart';
import 'package:flax/l10n/app_localizations.dart';
import 'package:flax/services/cache/audio_cache_service.dart';
import 'package:flax/services/cache/storage_manager.dart';
import 'package:flax/services/database/tables/orderings.dart';
import 'package:flax/services/metadata/metadata_sync_service.dart';
import 'package:flax/services/platform/background_sync_service.dart';
import 'package:flax/services/subsonic/subsonic_client.dart';
import 'package:flax/shared/widgets/art_cache.dart';
import 'package:flax/shared/widgets/up_back_button.dart';
import 'package:flax/shared/widgets/window_buttons.dart';

class MetadataCachingScreen extends ConsumerWidget {
  const MetadataCachingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final server = ref.watch(activeServerProvider);
    final tasks = ref.watch(taskRegistryProvider);
    final activeTask = tasks
        .where(
          (t) =>
              (t.kind == TaskKind.metadataCrawl ||
                  t.kind == TaskKind.artPrecache) &&
              t.state.isActive,
        )
        .firstOrNull;

    if (server == null) {
      return Scaffold(
        appBar: AppBar(
          // Keeps the title out from under the window controls.
          actions: [SizedBox(width: WindowControlsInset.of(context))],
          leading: const UpBackButton(fallbackLocation: '/settings'),
          title: const Text('Caching'),
        ),
        body: const Center(child: Text('No server connected')),
      );
    }
    ref.listen<List<Task>>(taskRegistryProvider, (prev, next) {
      final prevActive =
          prev
              ?.where(
                (t) =>
                    (t.kind == TaskKind.metadataCrawl ||
                        t.kind == TaskKind.audioDownload) &&
                    t.state.isActive,
              )
              .isNotEmpty ??
          false;
      final nextActive = next
          .where(
            (t) =>
                (t.kind == TaskKind.metadataCrawl ||
                    t.kind == TaskKind.audioDownload) &&
                t.state.isActive,
          )
          .isNotEmpty;
      if (prevActive && !nextActive) {
        ref.invalidate(metadataCacheSummaryProvider(server.id));
        ref.invalidate(audioCacheSummaryProvider(server.id));
      }
    });

    final summaryAsync = ref.watch(metadataCacheSummaryProvider(server.id));
    final audioSummaryAsync = ref.watch(audioCacheSummaryProvider(server.id));
    final audioSummary =
        audioSummaryAsync.valueOrNull ?? const AudioCacheSummary();
    final config = server.metadataCacheConfig;
    final hasMigrationAlert =
        ref.watch(serverMigrationAlertProvider)[server.id] ?? false;

    return Scaffold(
      appBar: AppBar(
        // Keeps the title out from under the window controls.
        actions: [SizedBox(width: WindowControlsInset.of(context))],
        leading: const UpBackButton(fallbackLocation: '/settings'),
        title: const Text('Caching'),
      ),
      body: ListView(
        children: [
          if (hasMigrationAlert)
            _MigrationWarningCard(
              server: server,
              onReset: () => _showResetAndResyncDialog(context, ref, server),
              onDismiss: () async {
                await ref
                    .read(libraryDaoProvider)
                    .deleteSyncValue(server.id, SyncKeys.migrationDetected);
                ref
                    .read(serverMigrationAlertProvider.notifier)
                    .clearAlert(server.id);
              },
            ),
          // ── Cache Status Overview ──
          _SectionTitle(title: 'Cache Status'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: summaryAsync.when(
              skipLoadingOnReload: true,
              loading: () => const Card(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(
                    child: SizedBox(
                      height: 24,
                      width: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                ),
              ),
              error: (err, _) => Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text('Error reading cache status: $err'),
                ),
              ),
              data: (summary) => _CacheStatusCard(
                summary: summary,
                audioSummary: audioSummary,
                config: config,
              ),
            ),
          ),
          const Divider(),

          // ── Artwork Quality Tiers ──
          _SectionTitle(title: 'Offline Artwork Quality'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Text(
              'Select resolution tiers for caching covers and artist images offline.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          ListTile(
            title: const Text('Album Art Quality'),
            subtitle: const Text(
              'Cover art resolution (Low: 256px, Medium: 512px, Original)',
            ),
            trailing: DropdownButton<MetadataQuality>(
              value: config.albumArtQuality,
              underline: const SizedBox.shrink(),
              borderRadius: BorderRadius.circular(8),
              items: MetadataQuality.values
                  .map((q) => DropdownMenuItem(value: q, child: Text(q.label)))
                  .toList(),
              onChanged: (q) {
                if (q != null) {
                  _updateConfig(
                    ref,
                    server,
                    config.copyWith(albumArtQuality: q),
                  );
                }
              },
            ),
          ),
          ListTile(
            title: const Text('Artist Art Quality'),
            subtitle: const Text('Artist photo and avatar resolution'),
            trailing: DropdownButton<MetadataQuality>(
              value: config.artistArtQuality,
              underline: const SizedBox.shrink(),
              borderRadius: BorderRadius.circular(8),
              items: MetadataQuality.values
                  .map((q) => DropdownMenuItem(value: q, child: Text(q.label)))
                  .toList(),
              onChanged: (q) {
                if (q != null) {
                  _updateConfig(
                    ref,
                    server,
                    config.copyWith(artistArtQuality: q),
                  );
                }
              },
            ),
          ),
          const Divider(),

          // ── Artist Info & Concurrency ──
          _SectionTitle(title: 'Artist Information & Metadata Sync'),
          SwitchListTile(
            title: const Text('Cache Artist Info'),
            subtitle: const Text(
              'Biographies, genres, and MusicBrainz IDs (~1 MB library total)',
            ),
            value: config.cacheArtistInfo,
            onChanged: (v) {
              _updateConfig(ref, server, config.copyWith(cacheArtistInfo: v));
            },
          ),
          ListTile(
            title: const Text('Metadata & Art Sync Workers'),
            subtitle: const Text(
              'Parallel workers during library metadata and artwork sync',
            ),
            trailing: DropdownButton<int>(
              value: config.concurrency,
              underline: const SizedBox.shrink(),
              borderRadius: BorderRadius.circular(8),
              items: [1, 2, 3, 4, 6, 8, 12, 16, 24]
                  .map(
                    (t) => DropdownMenuItem(
                      value: t,
                      child: Text(
                        '$t ${t == 1 ? "worker" : "workers"}${t == 4 ? " (default)" : ""}',
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (c) {
                if (c != null) {
                  _updateConfig(ref, server, config.copyWith(concurrency: c));
                }
              },
            ),
          ),
          const Divider(),

          // ── Synchronization Controls ──
          _SectionTitle(title: 'Synchronization'),
          if (activeTask != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Card(
                color: theme.colorScheme.surfaceContainerHighest,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              activeTask.label,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            '${activeTask.itemsDone} / ${activeTask.itemsTotal ?? "?"}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (activeTask.ratePerSecond != null &&
                              activeTask.state == TaskState.running)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.primary.withValues(
                                  alpha: 0.15,
                                ),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                formatRate(
                                  activeTask.ratePerSecond!,
                                  activeTask.kind.unit,
                                ),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.primary,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          if (activeTask.eta != null &&
                              activeTask.state == TaskState.running)
                            Text(
                              'ETA: ${formatEta(activeTask.eta!)}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: activeTask.fraction,
                          minHeight: 5,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              activeTask.note ?? 'Processing...',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 4,
                              ),
                            ),
                            onPressed: () {
                              ref.read(metadataSyncServiceProvider).cancel();
                            },
                            child: const Text('Cancel'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ] else ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FilledButton.icon(
                    onPressed: () =>
                        _startSyncWithNetworkCheck(context, ref, server),
                    icon: const Icon(Icons.sync),
                    label: Text(
                      summaryAsync.valueOrNull?.isFullyCached ?? false
                          ? 'Sync Again (Incremental)'
                          : 'Sync Metadata & Art Now',
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Sync is incremental: only missing or updated artwork and metadata are downloaded. Already cached items are skipped.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const Divider(),

          if (Platform.isAndroid) ...[
            _SectionTitle(title: 'Automated Background Sync'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                'Automatically sync new library metadata and album covers in the background using Android WorkManager.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            SwitchListTile(
              title: const Text('Nightly Background Sync'),
              subtitle: const Text(
                'Crawl newest releases and cache missing artwork in the background',
              ),
              value: config.backgroundSyncEnabled,
              onChanged: (v) {
                final newConfig = config.copyWith(backgroundSyncEnabled: v);
                _updateConfig(ref, server, newConfig);
                if (v) {
                  ref
                      .read(backgroundSyncServiceProvider)
                      .schedulePeriodicSync(
                        intervalHours: newConfig.backgroundSyncIntervalHours,
                        requiresCharging:
                            newConfig.backgroundSyncRequiresCharging,
                        wifiOnly: newConfig.backgroundSyncWifiOnly,
                        fullMetadata: newConfig.backgroundSyncFullMetadata,
                      );
                } else {
                  ref.read(backgroundSyncServiceProvider).cancelPeriodicSync();
                }
              },
            ),
            if (config.backgroundSyncEnabled) ...[
              SwitchListTile(
                title: const Text('Full Library Metadata Sync'),
                subtitle: const Text(
                  'Deep scan all albums, artists, and missing artwork rather than only recent additions and favorites',
                ),
                value: config.backgroundSyncFullMetadata,
                onChanged: (v) {
                  final newConfig = config.copyWith(
                    backgroundSyncFullMetadata: v,
                  );
                  _updateConfig(ref, server, newConfig);
                  ref
                      .read(backgroundSyncServiceProvider)
                      .schedulePeriodicSync(
                        intervalHours: newConfig.backgroundSyncIntervalHours,
                        requiresCharging:
                            newConfig.backgroundSyncRequiresCharging,
                        wifiOnly: newConfig.backgroundSyncWifiOnly,
                        fullMetadata: newConfig.backgroundSyncFullMetadata,
                      );
                },
              ),
              SwitchListTile(
                title: const Text('Require Charging'),
                subtitle: const Text(
                  'Only run background sync when device is connected to power',
                ),
                value: config.backgroundSyncRequiresCharging,
                onChanged: (v) {
                  final newConfig = config.copyWith(
                    backgroundSyncRequiresCharging: v,
                  );
                  _updateConfig(ref, server, newConfig);
                  ref
                      .read(backgroundSyncServiceProvider)
                      .schedulePeriodicSync(
                        intervalHours: newConfig.backgroundSyncIntervalHours,
                        requiresCharging:
                            newConfig.backgroundSyncRequiresCharging,
                        wifiOnly: newConfig.backgroundSyncWifiOnly,
                        fullMetadata: newConfig.backgroundSyncFullMetadata,
                      );
                },
              ),
              SwitchListTile(
                title: const Text('Wi-Fi Only'),
                subtitle: const Text(
                  'Only run background sync on unmetered Wi-Fi connections',
                ),
                value: config.backgroundSyncWifiOnly,
                onChanged: (v) {
                  final newConfig = config.copyWith(backgroundSyncWifiOnly: v);
                  _updateConfig(ref, server, newConfig);
                  ref
                      .read(backgroundSyncServiceProvider)
                      .schedulePeriodicSync(
                        intervalHours: newConfig.backgroundSyncIntervalHours,
                        requiresCharging:
                            newConfig.backgroundSyncRequiresCharging,
                        wifiOnly: newConfig.backgroundSyncWifiOnly,
                        fullMetadata: newConfig.backgroundSyncFullMetadata,
                      );
                },
              ),
              Consumer(
                builder: (context, ref, _) {
                  final syncStatusAsync = ref.watch(
                    backgroundSyncStatusProvider,
                  );
                  final status = syncStatusAsync.valueOrNull;
                  final lastTime = status?.lastSyncTimestamp;
                  final lastTimeStr = lastTime != null
                      ? 'Last background sync: ${_formatRelativeTime(lastTime)}'
                      : 'Last background sync: None yet';

                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      alignment: WrapAlignment.spaceBetween,
                      children: [
                        Text(
                          lastTimeStr,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () async {
                            await ref
                                .read(backgroundSyncServiceProvider)
                                .triggerImmediateSync();
                            ref.invalidate(backgroundSyncStatusProvider);
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Background sync worker triggered',
                                  ),
                                ),
                              );
                            }
                          },
                          icon: const Icon(Icons.play_arrow, size: 16),
                          label: const Text('Test Sync Worker'),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
            const Divider(),
          ],

          // ── Audio Caching ──
          _SectionTitle(title: 'Audio Caching'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Text(
              'Configure offline downloads and automatic caching for streamed tracks.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Consumer(
            builder: (context, ref, _) {
              final audioConfig = ref.watch(audioCacheConfigProvider);
              final l10n = AppLocalizations.of(context);
              final isMobile = Platform.isAndroid || Platform.isIOS;

              return Column(
                children: [
                  if (isMobile) ...[_StorageLocationTile(server: server)],
                  SwitchListTile(
                    title: const Text('Auto-Cache Streamed Music'),
                    subtitle: const Text(
                      'Automatically save streamed tracks to local cache for offline playback',
                    ),
                    value: audioConfig.autoCacheStreamed,
                    onChanged: (val) {
                      ref
                          .read(audioCacheConfigProvider.notifier)
                          .setAutoCacheStreamed(val);
                    },
                  ),
                  ListTile(
                    title: Text(
                      l10n?.streamedMusicLimit ?? 'Streamed Music Limit',
                    ),
                    subtitle: Text(
                      l10n?.streamedMusicLimitDescription ??
                          'How much auto-cached music to keep. The longest unplayed is removed first. Your downloads are never removed.',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          audioConfig.limitDisplayString,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(Icons.chevron_right, size: 20),
                      ],
                    ),
                    onTap: () =>
                        _showCacheSizeDialog(context, ref, audioConfig),
                  ),
                  ListTile(
                    title: const Text('Audio Download Workers'),
                    subtitle: const Text(
                      'Parallel download workers when caching songs, albums, and artists',
                    ),
                    trailing: DropdownButton<int>(
                      value: audioConfig.downloadConcurrency,
                      underline: const SizedBox.shrink(),
                      borderRadius: BorderRadius.circular(8),
                      items: [1, 2, 3, 4, 6, 8]
                          .map(
                            (t) => DropdownMenuItem(
                              value: t,
                              child: Text(
                                '$t ${t == 1 ? "worker" : "workers"}${t == 4 ? " (default)" : ""}',
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (val) {
                        if (val != null) {
                          ref
                              .read(audioCacheConfigProvider.notifier)
                              .setDownloadConcurrency(val);
                        }
                      },
                    ),
                  ),
                ],
              );
            },
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: OutlinedButton.icon(
              onPressed: () async {
                final confirm = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('Clear Audio Cache?'),
                    content: const Text(
                      'This will remove all downloaded and cached audio files from disk.',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Cancel'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Clear'),
                      ),
                    ],
                  ),
                );
                if (confirm == true) {
                  await ref.read(audioCacheServiceProvider).clearAudioCache();
                  ref.invalidate(audioCacheSummaryProvider(server.id));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Audio cache cleared')),
                    );
                  }
                }
              },
              icon: const Icon(Icons.music_off_outlined),
              label: const Text('Clear Audio Cache'),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: OutlinedButton.icon(
              onPressed: () async {
                final confirm = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('Clear Metadata & Artwork Cache?'),
                    content: const Text(
                      'This will remove all locally cached album covers and artist images from disk.',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Cancel'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Clear'),
                      ),
                    ],
                  ),
                );
                if (confirm == true) {
                  await ArtCache.instance.emptyCache();
                  ref.invalidate(metadataCacheSummaryProvider(server.id));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Metadata & artwork cache cleared'),
                      ),
                    );
                  }
                }
              },
              icon: const Icon(Icons.delete_outline),
              label: const Text('Clear Metadata & Artwork Cache'),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: OutlinedButton.icon(
              onPressed: () async {
                final confirm = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('Clean Orphaned Files?'),
                    content: const Text(
                      'Scans cached audio and lyrics on disk and deletes any files whose songs no longer exist in your local library.\n\nThis safely reclaims storage without deleting current library tracks.',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Cancel'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Clean'),
                      ),
                    ],
                  ),
                );
                if (confirm == true) {
                  final result = await ref
                      .read(audioCacheServiceProvider)
                      .cleanupOrphanedFiles(server.id);
                  ref.invalidate(audioCacheSummaryProvider(server.id));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          result.filesDeleted > 0
                              ? 'Removed ${result.filesDeleted} orphaned file${result.filesDeleted == 1 ? "" : "s"} (${result.freedDisplayString} freed)'
                              : 'No orphaned files found',
                        ),
                      ),
                    );
                  }
                }
              },
              icon: const Icon(Icons.cleaning_services_outlined),
              label: const Text('Clean Orphaned Files'),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: theme.colorScheme.error,
                side: BorderSide(color: theme.colorScheme.error),
              ),
              onPressed: () => _showResetAndResyncDialog(context, ref, server),
              icon: const Icon(Icons.restart_alt),
              label: const Text('Reset & Re-sync Server Library'),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  void _updateConfig(WidgetRef ref, Server server, MetadataCacheConfig config) {
    ref
        .read(serverListProvider.notifier)
        .updateServer(server.copyWith(metadataCacheConfig: config));
    ref.invalidate(metadataCacheSummaryProvider(server.id));
  }

  Future<void> _showResetAndResyncDialog(
    BuildContext context,
    WidgetRef ref,
    Server server,
  ) async {
    final theme = Theme.of(context);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reset & Re-sync Library?'),
        content: const Text(
          'This will remove all downloaded audio, lyrics, cached artwork, and local library metadata for this server, and immediately perform a fresh synchronization.\n\nRecommended if your server upgraded to Navidrome 0.64.0 or re-encoded its library item IDs.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: theme.colorScheme.error,
              foregroundColor: theme.colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Reset & Re-sync'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      await ref.read(audioCacheServiceProvider).resetServerData(server.id);
      await ref
          .read(libraryDaoProvider)
          .deleteSyncValue(server.id, SyncKeys.migrationDetected);
      ref.read(serverMigrationAlertProvider.notifier).clearAlert(server.id);
      ref.invalidate(audioCacheSummaryProvider(server.id));
      ref.invalidate(metadataCacheSummaryProvider(server.id));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Library reset. Starting synchronization...'),
          ),
        );
        _startSyncWithNetworkCheck(context, ref, server);
      }
    }
  }

  Future<void> _startSyncWithNetworkCheck(
    BuildContext context,
    WidgetRef ref,
    Server server,
  ) async {
    final syncService = ref.read(metadataSyncServiceProvider);
    final client =
        ref.read(subsonicClientProvider) ?? SubsonicClient(server: server);
    final dao = ref.read(libraryDaoProvider);

    final isCellular = await syncService.isCellularConnection();
    if (isCellular && context.mounted) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Cellular Connection Detected'),
          content: const Text(
            'You are connected via mobile data. Pre-caching metadata and artwork can consume significant cellular bandwidth.\n\nDo you want to proceed with the sync?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Proceed'),
            ),
          ],
        ),
      );

      if (proceed != true) return;
    }

    await syncService.startSync(server: server, client: client, dao: dao);
    ref.invalidate(metadataCacheSummaryProvider(server.id));
  }

  Future<void> _showCacheSizeDialog(
    BuildContext context,
    WidgetRef ref,
    AudioCacheConfig audioConfig,
  ) async {
    final controller = TextEditingController(
      text: audioConfig.rollingCacheLimitMb > 0
          ? '${audioConfig.rollingCacheLimitGb}'
          : '0',
    );

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final l10n = AppLocalizations.of(ctx);
        return AlertDialog(
          title: Text(l10n?.streamedMusicLimit ?? 'Streamed Music Limit'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n?.streamedMusicLimitDescription ??
                      'How much auto-cached music to keep. The longest unplayed is removed first. Your downloads are never removed.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Quick Presets:',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _PresetChip(label: '1 GB', gb: 1, controller: controller),
                    _PresetChip(label: '2 GB', gb: 2, controller: controller),
                    _PresetChip(label: '5 GB', gb: 5, controller: controller),
                    _PresetChip(label: '10 GB', gb: 10, controller: controller),
                    _PresetChip(label: '20 GB', gb: 20, controller: controller),
                    _PresetChip(label: '50 GB', gb: 50, controller: controller),
                    _PresetChip(
                      label: 'Unlimited',
                      gb: 0,
                      controller: controller,
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                TextField(
                  controller: controller,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Custom Limit (in GB)',
                    hintText: 'Enter GB (0 for unlimited)',
                    suffixText: 'GB',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final text = controller.text.trim();
                final parsed = double.tryParse(text);
                if (parsed != null && parsed >= 0) {
                  ref
                      .read(audioCacheConfigProvider.notifier)
                      .setRollingCacheLimitGb(parsed);
                  Navigator.pop(ctx);
                }
              },
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
  }
}

class _PresetChip extends StatelessWidget {
  final String label;
  final double gb;
  final TextEditingController controller;

  const _PresetChip({
    required this.label,
    required this.gb,
    required this.controller,
  });

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      label: Text(label),
      onPressed: () {
        controller.text = gb == 0 ? '0' : gb.round().toString();
      },
    );
  }
}

class _StorageLocationTile extends ConsumerStatefulWidget {
  final Server server;
  const _StorageLocationTile({required this.server});

  @override
  ConsumerState<_StorageLocationTile> createState() =>
      _StorageLocationTileState();
}

class _StorageLocationTileState extends ConsumerState<_StorageLocationTile> {
  List<StorageVolume> _volumes = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadVolumes();
  }

  Future<void> _loadVolumes() async {
    final vols = await StorageManager.getAvailableStorageVolumes();
    if (mounted) {
      setState(() {
        _volumes = vols;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final audioConfig = ref.watch(audioCacheConfigProvider);

    final activeVolume =
        _volumes
            .where((v) => v.id == audioConfig.storageLocationId)
            .firstOrNull ??
        _volumes.firstOrNull;

    final volumeLabel = activeVolume?.label ?? 'Internal Storage';
    final freeSpaceStr = activeVolume != null && activeVolume.availableBytes > 0
        ? ' · ${formatBytes(activeVolume.availableBytes)} free'
        : '';

    return ListTile(
      title: const Text('Cache Storage Location'),
      subtitle: Text('$volumeLabel$freeSpaceStr'),
      trailing: _loading
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.sd_card_outlined, size: 20),
                const SizedBox(width: 4),
                const Icon(Icons.chevron_right, size: 20),
              ],
            ),
      onTap: _loading || _volumes.isEmpty
          ? null
          : () => _showLocationPicker(context, activeVolume),
    );
  }

  Future<void> _showLocationPicker(
    BuildContext context,
    StorageVolume? currentVolume,
  ) async {
    final selected = await showModalBottomSheet<StorageVolume>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Select Storage Location',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Choose where to store offline downloads and audio caches.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                ..._volumes.map((vol) {
                  final isSelected = vol.id == currentVolume?.id;
                  final usedFraction = vol.totalBytes > 0
                      ? ((vol.totalBytes - vol.availableBytes) / vol.totalBytes)
                            .clamp(0.0, 1.0)
                      : 0.0;

                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    elevation: isSelected ? 2 : 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: isSelected
                            ? theme.colorScheme.primary
                            : theme.colorScheme.outlineVariant,
                        width: isSelected ? 2 : 1,
                      ),
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => Navigator.pop(ctx, vol),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  vol.isRemovable
                                      ? Icons.sd_card
                                      : Icons.phone_android,
                                  color: isSelected
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        vol.label,
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.bold,
                                            ),
                                      ),
                                      Text(
                                        '${formatBytes(vol.availableBytes)} free of ${formatBytes(vol.totalBytes)} · 1.5 GB safety buffer',
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: theme
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                            ),
                                      ),
                                      Text(
                                        vol.path,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              fontFamily: 'monospace',
                                              fontSize: 11,
                                              color: theme
                                                  .colorScheme
                                                  .onSurfaceVariant
                                                  .withValues(alpha: 0.8),
                                            ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ),
                                ),
                                if (isSelected)
                                  Icon(
                                    Icons.check_circle,
                                    color: theme.colorScheme.primary,
                                  ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            LinearProgressIndicator(
                              value: usedFraction,
                              backgroundColor:
                                  theme.colorScheme.surfaceContainerHighest,
                              valueColor: AlwaysStoppedAnimation(
                                usedFraction > 0.9
                                    ? theme.colorScheme.error
                                    : theme.colorScheme.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              ],
            ),
          ),
        );
      },
    );

    if (selected != null && selected.id != currentVolume?.id && mounted) {
      await _confirmAndSwitchStorage(selected);
    }
  }

  Future<void> _confirmAndSwitchStorage(StorageVolume targetVolume) async {
    final audioService = ref.read(audioCacheServiceProvider);
    final currentBytes = await audioService.getAudioCacheBytes();

    if (currentBytes > 0 && mounted) {
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Switch Storage Location'),
          content: Text(
            'You have ${formatBytes(currentBytes)} of cached audio. Would you like to migrate your cached files to "${targetVolume.label}", or start clean?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'clear'),
              child: const Text('Start Clean'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'migrate'),
              child: const Text('Migrate Files'),
            ),
          ],
        ),
      );

      if (action == 'cancel' || action == null || !mounted) return;

      final migrate = action == 'migrate';
      if (migrate) {
        await _showMigrationProgressDialog(targetVolume);
      } else {
        await audioService.switchStorageLocation(
          targetVolume,
          migrateData: false,
        );
        ref.invalidate(audioCacheSummaryProvider(widget.server.id));
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Switched cache storage to ${targetVolume.label}'),
            ),
          );
        }
      }
    } else {
      await audioService.switchStorageLocation(
        targetVolume,
        migrateData: false,
      );
      ref.invalidate(audioCacheSummaryProvider(widget.server.id));
    }
  }

  /// Runs the migration behind a progress dialog.
  ///
  /// The migration starts here, once. Started from the dialog's builder, it
  /// began again on every rebuild, and each rebuild reset the progress shown.
  Future<void> _showMigrationProgressDialog(StorageVolume targetVolume) async {
    final progress = ValueNotifier<(double, String)>((
      0.0,
      'Preparing migration...',
    ));
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);

    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => PopScope(
          canPop: false,
          child: ValueListenableBuilder<(double, String)>(
            valueListenable: progress,
            builder: (_, value, _) => AlertDialog(
              title: const Text('Migrating Cache Files'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LinearProgressIndicator(
                    value: value.$1 > 0 ? value.$1 : null,
                  ),
                  const SizedBox(height: 16),
                  Text(value.$2),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final success = await ref
        .read(audioCacheServiceProvider)
        .switchStorageLocation(
          targetVolume,
          migrateData: true,
          onProgress: (f, s) => progress.value = (f, s),
        );

    navigator.pop();
    progress.dispose();
    if (mounted) ref.invalidate(audioCacheSummaryProvider(widget.server.id));
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          success
              ? 'Successfully migrated cache to ${targetVolume.label}'
              : 'Migration failed. Reverted to previous storage.',
        ),
      ),
    );
  }
}

class _CacheStatusCard extends StatelessWidget {
  final MetadataCacheSummary summary;
  final AudioCacheSummary audioSummary;
  final MetadataCacheConfig config;

  const _CacheStatusCard({
    required this.summary,
    required this.audioSummary,
    required this.config,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totalBytes = summary.totalBytes + audioSummary.audioBytes;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Total Cached',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      formatBytes(totalBytes),
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ],
                ),
                if (summary.lastSyncedAt != null)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        'Last Synced',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _formatTimestamp(summary.lastSyncedAt!),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            const Divider(height: 24),
            _StatusRow(
              icon: Icons.album_outlined,
              label: 'Album Covers',
              cachedCount: summary.albumArtCached,
              totalCount: summary.albumArtTotal,
              bytes: summary.albumArtBytes,
              enabled: config.albumArtQuality != MetadataQuality.disabled,
            ),
            const SizedBox(height: 10),
            _StatusRow(
              icon: Icons.person_outline,
              label: 'Artist Photos',
              cachedCount: summary.artistArtCached,
              totalCount: summary.artistArtTotal,
              bytes: summary.artistArtBytes,
              enabled: config.artistArtQuality != MetadataQuality.disabled,
            ),
            const SizedBox(height: 10),
            _StatusRow(
              icon: Icons.description_outlined,
              label: 'Artist Biographies',
              cachedCount: summary.artistInfoCached,
              totalCount: summary.artistInfoTotal,
              bytes: summary.artistInfoBytes,
              enabled: config.cacheArtistInfo,
            ),
            const SizedBox(height: 10),
            _StatusRow(
              icon: Icons.music_note_outlined,
              label: 'Audio Cache',
              cachedCount: audioSummary.cachedSongCount,
              bytes: audioSummary.audioBytes,
              enabled: true,
            ),
          ],
        ),
      ),
    );
  }

  String _formatTimestamp(DateTime dt) {
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${dt.month}/${dt.day} ${dt.hour}:${dt.minute.toString().padLeft(2, '0')}';
  }
}

class _StatusRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final int cachedCount;
  final int? totalCount;
  final int bytes;
  final bool enabled;

  const _StatusRow({
    required this.icon,
    required this.label,
    required this.cachedCount,
    this.totalCount,
    required this.bytes,
    required this.enabled,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isComplete =
        enabled &&
        totalCount != null &&
        totalCount! > 0 &&
        cachedCount >= totalCount!;

    return Row(
      children: [
        Icon(
          icon,
          size: 20,
          color: enabled
              ? theme.colorScheme.onSurface
              : theme.colorScheme.outline,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    label,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: enabled ? null : theme.colorScheme.outline,
                    ),
                  ),
                  if (isComplete) ...[
                    const SizedBox(width: 6),
                    Icon(
                      Icons.check_circle,
                      size: 14,
                      color: theme.colorScheme.primary,
                    ),
                  ],
                ],
              ),
              Text(
                !enabled
                    ? 'Disabled'
                    : totalCount != null
                    ? '$cachedCount of $totalCount cached (${formatBytes(bytes)})'
                    : '$cachedCount ${cachedCount == 1 ? "track" : "tracks"} cached (${formatBytes(bytes)})',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;
  const _SectionTitle({required this.title});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        title,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: Theme.of(context).colorScheme.primary,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

String _formatRelativeTime(DateTime dt) {
  final now = DateTime.now();
  final diff = now.difference(dt);
  if (diff.inMinutes < 1) return 'Just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  return '${dt.month}/${dt.day} ${dt.hour}:${dt.minute.toString().padLeft(2, '0')}';
}

class _MigrationWarningCard extends StatelessWidget {
  final Server server;
  final VoidCallback onReset;
  final VoidCallback onDismiss;

  const _MigrationWarningCard({
    required this.server,
    required this.onReset,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Card(
        color: theme.colorScheme.errorContainer,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    color: theme.colorScheme.onErrorContainer,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Navidrome 0.64.0 Migration Detected',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Your server migrated its database IDs. Existing offline downloads and cached library records must be reset to stay in sync.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onErrorContainer,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: theme.colorScheme.error,
                      foregroundColor: theme.colorScheme.onError,
                    ),
                    onPressed: onReset,
                    child: const Text('Reset & Re-sync Now'),
                  ),
                  TextButton(
                    onPressed: onDismiss,
                    child: Text(
                      'Dismiss',
                      style: TextStyle(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
