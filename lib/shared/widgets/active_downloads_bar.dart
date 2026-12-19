import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flax/core/tasks/task.dart';
import 'package:flax/core/tasks/task_registry.dart';
import 'package:flax/l10n/app_localizations.dart';
import 'package:flax/services/cache/audio_cache_service.dart';
import 'package:flax/shared/widgets/hover_effects.dart';

/// What is downloading, above the mini player on every screen of the phone
/// layout, for as long as it runs. Tapping it opens Downloads.
///
/// It replaced a pill in the title bars of Artists, Albums and Playlists only.
/// An album is cached from its own page, which had no pill, so once the
/// snack bar's View button was gone nothing on screen led to the download.
///
/// Takes plain data and no providers; [ActiveDownloadsBar] is the wired one.
class ActiveDownloadsBarView extends StatelessWidget {
  const ActiveDownloadsBarView({
    super.key,
    required this.tasks,
    this.tracksRate = 0,
    this.onTap,
  });

  /// Active tasks only.
  final List<Task> tasks;

  /// Combined speed of the tracks in flight, for when no task has a rate yet.
  final double tracksRate;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    // Downloads are what the bar is for; other background work shows only when
    // it is all there is.
    final downloads = tasks
        .where((t) => t.kind == TaskKind.audioDownload)
        .toList();
    final shown = downloads.isNotEmpty ? downloads : tasks;
    if (shown.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final viewDownloads = l10n?.viewDownloads ?? 'View downloads';
    final title = shown.length == 1
        ? shown.first.label
        : l10n?.activeDownloadCount(shown.length) ??
              '${shown.length} downloads running';

    return Tooltip(
      message: viewDownloads,
      child: Material(
        color: theme.colorScheme.primaryContainer,
        child: HoverSurface(
          onTap: onTap,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LinearProgressIndicator(
                value: _fraction(shown),
                minHeight: 2,
                color: theme.colorScheme.primary,
                backgroundColor: theme.colorScheme.primary.withValues(
                  alpha: 0.2,
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 46),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.downloading,
                        size: 20,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onPrimaryContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        _detail(shown),
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.onPrimaryContainer,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right,
                        size: 20,
                        color: theme.colorScheme.onPrimaryContainer,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Progress across all of [tasks], or null until each one knows its total.
  static double? _fraction(List<Task> tasks) {
    double? ratio(int Function(Task) done, int? Function(Task) total) {
      var doneSum = 0;
      var totalSum = 0;
      for (final task in tasks) {
        final t = total(task);
        if (t == null || t <= 0) return null;
        doneSum += done(task);
        totalSum += t;
      }
      return (doneSum / totalSum).clamp(0.0, 1.0);
    }

    return ratio((t) => t.bytesDone, (t) => t.bytesTotal) ??
        ratio((t) => t.itemsDone, (t) => t.itemsTotal);
  }

  /// `3/11 · 2.5 MB/s`, or as much of it as is known.
  String _detail(List<Task> tasks) {
    final done = tasks.fold<int>(0, (sum, t) => sum + t.itemsDone);
    final total = tasks.every((t) => t.itemsTotal != null)
        ? tasks.fold<int>(0, (sum, t) => sum + t.itemsTotal!)
        : 0;
    final taskRate = tasks.fold<double>(
      0,
      (sum, t) => sum + (t.ratePerSecond ?? 0),
    );
    final rate = taskRate > 0 ? taskRate : tracksRate;
    return [
      if (total > 0) '$done/$total',
      if (rate > 0) formatRate(rate, tasks.first.kind.unit),
    ].join(' · ');
  }
}

class ActiveDownloadsBar extends ConsumerWidget {
  const ActiveDownloadsBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasks = ref.watch(activeTasksProvider);
    if (tasks.isEmpty) return const SizedBox.shrink();

    return ActiveDownloadsBarView(
      tasks: tasks,
      tracksRate: ref
          .watch(songDownloadProgressProvider)
          .values
          .fold<double>(0, (sum, p) => sum + p.speedBytesPerSec),
      onTap: () => context.push('/downloads'),
    );
  }
}
