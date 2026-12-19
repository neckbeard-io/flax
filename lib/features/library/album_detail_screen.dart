import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flax/core/providers/library_provider.dart';
import 'package:flax/core/providers/offline_mode_provider.dart';
import 'package:flax/domain/genres.dart';
import 'package:flax/domain/models/models.dart';
import 'package:flax/domain/repositories/library_repository.dart';
import 'package:flax/features/player/player_provider.dart';
import 'package:flax/features/settings/playback_settings.dart';
import 'package:flax/services/cache/audio_cache_service.dart';
import 'package:flax/shared/widgets/caching_snack_bar.dart';
import 'package:flax/shared/widgets/confirm_download.dart';
import 'package:flax/shared/widgets/cover_art_image.dart';
import 'package:flax/shared/widgets/favorite_button.dart';
import 'package:flax/shared/widgets/genre_chips.dart';
import 'package:flax/shared/widgets/hover_effects.dart';
import 'package:flax/shared/widgets/layout_metrics.dart';
import 'package:flax/shared/widgets/song_context_menu.dart';
import 'package:flax/shared/widgets/star_rating.dart';
import 'package:flax/shared/widgets/up_back_button.dart';

/// The album and its tracks, read from the local database. Issue #8.
///
/// Both are streams, so a favorite or a rating written anywhere — here, the
/// queue header, the mini player — lands in this screen with no invalidation.
/// The `ref.invalidate` calls these replaced existed only because each screen
/// held its own copy of the same track.
final albumDetailProvider = StreamProvider.family<Album, String>((
  ref,
  id,
) async* {
  final isOffline = ref.watch(isOfflineModeProvider);
  final repo = ref.watch(libraryRepositoryProvider);
  if (repo == null) throw Exception('No server');

  if (!isOffline) {
    repo.refreshAlbum(id).catchError((_) {});
  }

  // A null here means the album is genuinely gone from the cache, which for this
  // screen is an error rather than an empty state.
  yield* repo.watchAlbum(id).map((album) {
    if (album == null) throw Exception('Album not found');
    return album;
  });
});

final albumSongsProvider = StreamProvider.family<List<Song>, String>((
  ref,
  albumId,
) async* {
  final isOffline = ref.watch(isOfflineModeProvider);
  final repo = ref.watch(libraryRepositoryProvider);
  if (repo == null) {
    yield const [];
    return;
  }

  if (isOffline) {
    yield* repo.watchDownloadedAlbumSongs(albumId);
    return;
  }

  // Track listings only arrive with getAlbum, so unlike the album row itself
  // an empty or partial list here means "not fully fetched yet".
  final cached = await repo.watchAlbumSongs(albumId).first;
  if (cached.isNotEmpty) {
    yield cached;
    repo.refreshAlbum(albumId).catchError((_) {});
    yield* repo.watchAlbumSongs(albumId);
    return;
  }

  final downloaded = await repo.watchDownloadedAlbumSongs(albumId).first;
  if (downloaded.isNotEmpty) {
    yield downloaded;
    repo.refreshAlbum(albumId).catchError((_) {});
    yield* repo.watchAlbumSongs(albumId);
    return;
  }

  yield const [];
  repo.refreshAlbum(albumId).catchError((_) {});
  yield* repo.watchAlbumSongs(albumId);
});

class AlbumDetailScreen extends ConsumerWidget {
  final String albumId;
  const AlbumDetailScreen({super.key, required this.albumId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albumAsync = ref.watch(albumDetailProvider(albumId));
    final songsAsync = ref.watch(albumSongsProvider(albumId));
    final desktop = isDesktopLayout(context);

    return Scaffold(
      body: albumAsync.when(
        data: (album) {
          final page = CustomScrollView(
            slivers: [
              if (desktop)
                SliverToBoxAdapter(
                  child: _DesktopHeader(album: album, albumId: albumId),
                )
              else
                _MobileHeader(album: album, albumId: albumId),
              songsAsync.when(
                data: (songs) {
                  if (songs.isEmpty) {
                    return const SliverToBoxAdapter(child: SizedBox.shrink());
                  }
                  final genreColumn =
                      desktop && tracksNeedGenreColumn(album, songs);
                  return SliverMainAxisGroup(
                    slivers: [
                      if (desktop)
                        SliverToBoxAdapter(
                          child: TrackTableHeader(genreColumn: genreColumn),
                        ),
                      SliverList(
                        delegate: SliverChildBuilderDelegate(
                          (context, index) => TrackRow(
                            song: songs[index],
                            index: index,
                            songs: songs,
                            albumArtist: album.artistName,
                            desktop: desktop,
                            genreColumn: genreColumn,
                          ),
                          childCount: songs.length,
                        ),
                      ),
                      const SliverToBoxAdapter(child: SizedBox(height: 16)),
                    ],
                  );
                },
                loading: () => const SliverFillRemaining(
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (e, _) => SliverFillRemaining(
                  child: Center(child: Text('Error: $e')),
                ),
              ),
            ],
          );
          if (!desktop) return page;
          // Always present. Popping returns you to wherever you came from; with
          // nothing to pop — a deep link, or a directly launched screen — it
          // falls back to the album's artist, which is the page that contains
          // it. Hiding the button in that case left no way out at all.
          return PinnedBackBar(
            fallbackLocation: album.artistId != null
                ? '/artists/${album.artistId}'
                : '/albums',
            child: page,
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
      ),
    );
  }
}

/// Whether the desktop track table needs a GENRE column.
///
/// Only when some track's genres differ from the album's — the same rule as the
/// per-track artist line: repeating the album's genres on every row is noise.
/// Unknown genres on either side mean no column. During the backfill an album
/// row can arrive with every genre while its tracks still hold one, and
/// comparing those would show the column only to take it away again when the
/// refresh lands, shifting the table under the pointer.
@visibleForTesting
bool tracksNeedGenreColumn(Album album, List<Song> songs) {
  final albumGenres = album.genres;
  if (albumGenres == null) return false;
  var differs = false;
  for (final song in songs) {
    final genres = song.genres;
    if (genres == null) return false;
    if (!sameGenres(genres, albumGenres)) differs = true;
  }
  return differs;
}

/// Album-level rating and favorite.
///
/// Both write to the local database first and push to the server behind that, so
/// the glyph responds immediately and a failed push leaves the row dirty for
/// retry rather than reverting under the user.
class _AlbumActions extends ConsumerWidget {
  const _AlbumActions({
    required this.album,
    required this.albumId,
    this.size = 22,
  });

  final Album album;
  final String albumId;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final downloadedAlbumIds =
        ref.watch(downloadedAlbumIdsProvider).valueOrNull ?? const {};
    final anyDownloadedAlbumIds =
        ref.watch(anyDownloadedAlbumIdsProvider).valueOrNull ?? const {};
    final isFullyCached = downloadedAlbumIds.contains(album.id);
    final hasCachedTracks = anyDownloadedAlbumIds.contains(album.id);
    final isPartiallyCached = hasCachedTracks && !isFullyCached;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // No invalidate on either of these: the write lands in the database and
        // the stream carries it back here and to every other view of the same
        // album. It is also optimistic, so the glyph changes immediately rather
        // than after a round trip.
        StarRating(
          rating: album.userRating ?? 0,
          size: size,
          onRatingChanged: (rating) async {
            await ref
                .read(libraryRepositoryProvider)
                ?.setRating(
                  EntityRef(EntityType.album, album.id),
                  rating: rating,
                );
          },
        ),
        const SizedBox(width: 8),
        FavoriteButton(
          isFavorite: album.starred,
          size: size,
          onToggle: () async {
            await ref
                .read(libraryRepositoryProvider)
                ?.setFavorite(
                  EntityRef(EntityType.album, album.id),
                  favorite: !album.starred,
                );
          },
        ),
        const SizedBox(width: 8),
        if (isFullyCached)
          HoverIcon(
            icon: Icons.offline_pin,
            size: size,
            color: theme.colorScheme.primary,
            tooltip: 'Remove album from cache',
            onTap: () {
              ref.read(audioCacheServiceProvider).removeCachedAlbum(album.id);
              showCacheRemovedSnackBar(
                context,
                message: 'Removed "${album.name}" from offline cache',
              );
            },
          )
        else if (isPartiallyCached) ...[
          HoverIcon(
            icon: Icons.download_for_offline_outlined,
            size: size,
            color: theme.colorScheme.primary,
            tooltip: 'Complete album caching',
            onTap: () {
              ref
                  .read(audioCacheServiceProvider)
                  .cacheAlbum(album.id, confirm: confirmDownload(context));
              showCachingSnackBar(
                context,
                message: 'Caching "${album.name}"...',
              );
            },
          ),
          const SizedBox(width: 8),
          HoverIcon(
            icon: Icons.delete_outline,
            size: size,
            color: theme.colorScheme.onSurfaceVariant,
            tooltip: 'Remove cached tracks',
            onTap: () {
              ref.read(audioCacheServiceProvider).removeCachedAlbum(album.id);
              showCacheRemovedSnackBar(
                context,
                message: 'Removed "${album.name}" from offline cache',
              );
            },
          ),
        ] else
          HoverIcon(
            icon: Icons.download,
            size: size,
            color: theme.colorScheme.onSurfaceVariant,
            tooltip: 'Cache album offline',
            onTap: () {
              ref
                  .read(audioCacheServiceProvider)
                  .cacheAlbum(album.id, confirm: confirmDownload(context));
              showCachingSnackBar(
                context,
                message: 'Caching "${album.name}"...',
              );
            },
          ),
      ],
    );
  }
}

/// Play / Next / Last, matching the reference layout.
class _AlbumPlayActions extends ConsumerWidget {
  const _AlbumPlayActions({required this.albumId});

  final String albumId;

  List<Song> _songs(WidgetRef ref) =>
      ref.read(albumSongsProvider(albumId)).valueOrNull ?? const [];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilledButton.icon(
          onPressed: () {
            final songs = _songs(ref);
            if (songs.isEmpty) return;
            ref
                .read(playerProvider.notifier)
                .playSong(songs.first, queue: songs, index: 0);
            if (ref.read(playbackSettingsProvider).autoSwitchToNowPlaying) {
              context.push('/now-playing');
            }
          },
          icon: const Icon(Icons.play_arrow, size: 18),
          label: const Text('Play'),
        ),
        OutlinedButton.icon(
          onPressed: () =>
              ref.read(playerProvider.notifier).playNext(_songs(ref)),
          icon: const Icon(Icons.playlist_play, size: 18),
          label: const Text('Next'),
        ),
        OutlinedButton.icon(
          onPressed: () =>
              ref.read(playerProvider.notifier).addToQueue(_songs(ref)),
          icon: const Icon(Icons.playlist_add, size: 18),
          label: const Text('Last'),
        ),
      ],
    );
  }
}

/// Desktop header: large square art beside the album's details.
///
/// Deliberately not the collapsing image the phone uses — a full-bleed cover
/// behind text wastes the width a desktop window has, and the art is worth
/// showing undistorted at size.
class _DesktopHeader extends StatelessWidget {
  const _DesktopHeader({required this.album, required this.albumId});

  final Album album;
  final String albumId;

  @override
  Widget build(BuildContext context) {
    // The back button is above the scroll view, in PinnedBackBar.
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
      child: LayoutBuilder(
        builder: (context, constraints) => _details(
          context,
          // Full size wherever it fits. Beside the sidebar on a portrait
          // tablet a 240px cover left the details too narrow for the
          // play buttons.
          coverSize: (constraints.maxWidth * 0.3).clamp(160.0, 240.0),
        ),
      ),
    );
  }

  Widget _details(BuildContext context, {required double coverSize}) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: coverSize,
          height: coverSize,
          child: CoverArtImage(
            coverArtId: album.coverArtId,
            borderRadius: BorderRadius.circular(8),
          ),
        ),
        const SizedBox(width: 24),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'ALBUM',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                album.name,
                style: theme.textTheme.displaySmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  height: 1.1,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                [
                  if (album.year != null) '${album.year}',
                  '${album.songCount} '
                      '${album.songCount == 1 ? "track" : "tracks"}',
                  formatDuration(album.duration),
                ].join(' · '),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
              if (album.artistName != null)
                HoverLink(
                  text: album.artistName!,
                  onTap: album.artistId != null
                      ? () => context.push('/artists/${album.artistId}')
                      : null,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              // Every genre: a desktop header has the room, and this
              // is the one place that lists them all.
              if (album.displayGenres.isNotEmpty) ...[
                const SizedBox(height: 12),
                GenreChips(genres: album.displayGenres),
              ],
              const SizedBox(height: 16),
              // Each group wraps whole, so a narrow header moves the
              // rating below the buttons rather than squeezing them.
              Wrap(
                spacing: 16,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _AlbumPlayActions(albumId: albumId),
                  _AlbumActions(album: album, albumId: albumId),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Phone header: the existing collapsing cover, plus the album actions.
class _MobileHeader extends StatelessWidget {
  const _MobileHeader({required this.album, required this.albumId});

  final Album album;
  final String albumId;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SliverMainAxisGroup(
      slivers: [
        SliverAppBar(
          expandedHeight: 280,
          pinned: true,
          flexibleSpace: FlexibleSpaceBar(
            title: Text(album.name, style: const TextStyle(fontSize: 16)),
            background: Stack(
              fit: StackFit.expand,
              children: [
                CoverArtImage(coverArtId: album.coverArtId),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black87],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (album.artistName != null)
                  HoverLink(
                    text: album.artistName!,
                    onTap: album.artistId != null
                        ? () => context.push('/artists/${album.artistId}')
                        : null,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: album.artistId != null
                          ? theme.colorScheme.primary
                          : null,
                    ),
                  ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (album.year != null) '${album.year}',
                    '${album.songCount} tracks',
                    formatDuration(album.duration),
                  ].join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                // One line on a phone: wrapping a compilation's genres would
                // push the tracks down by rows. The rest are a tap away.
                if (album.displayGenres.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  GenreChips(
                    genres: album.displayGenres,
                    singleLine: true,
                    size: GenreChipSize.touch,
                    onMore: () => showGenresSheet(
                      context,
                      title: album.name,
                      genres: album.displayGenres,
                    ),
                  ),
                  const SizedBox(height: 4),
                ] else
                  const SizedBox(height: 10),
                _AlbumPlayActions(albumId: albumId),
                const SizedBox(height: 8),
                _AlbumActions(album: album, albumId: albumId, size: 24),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Column headings for the desktop track table.
class TrackTableHeader extends StatelessWidget {
  const TrackTableHeader({super.key, required this.genreColumn});

  final bool genreColumn;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      letterSpacing: 0.8,
      fontWeight: FontWeight.w600,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 6),
      child: Column(
        children: [
          Row(
            children: [
              SizedBox(width: 32, child: Text('#', style: style)),
              const SizedBox(width: 8),
              Expanded(child: Text('TITLE', style: style)),
              if (genreColumn)
                SizedBox(
                  width: TrackRow.genreWidth,
                  child: Text('GENRE', style: style),
                ),
              SizedBox(
                width: TrackRow.ratingWidth,
                child: Text('RATING', style: style),
              ),
              SizedBox(
                width: 56,
                child: Icon(
                  Icons.access_time,
                  size: 14,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              SizedBox(
                width: 40,
                child: Icon(
                  Icons.favorite_border,
                  size: 14,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Divider(height: 1, color: theme.colorScheme.outlineVariant),
        ],
      ),
    );
  }
}

/// One track. On desktop this is a table row with rating and favorite columns;
/// on a phone it keeps the list-tile shape and shows only the favorite, since
/// five stars per row does not fit a narrow screen.
///
/// Shared by albums and playlists; the row plays [songs] from [index] either way.
class TrackRow extends ConsumerWidget {
  const TrackRow({
    super.key,
    required this.song,
    required this.index,
    required this.songs,
    required this.desktop,
    this.albumArtist,
    this.number,
    this.genreColumn = false,
  });

  final Song song;
  final int index;
  final List<Song> songs;
  final bool desktop;

  /// The artist every track shares, left off rows that match it.
  final String? albumArtist;

  /// The number to show, when it isn't the track's own number on its album.
  final int? number;
  final bool genreColumn;

  static const ratingWidth = 96.0;
  static const genreWidth = 200.0;

  void _play(BuildContext context, WidgetRef ref) {
    ref
        .read(playerProvider.notifier)
        .playSong(song, queue: songs, index: index);
    if (ref.read(playbackSettingsProvider).autoSwitchToNowPlaying) {
      context.push('/now-playing');
    }
  }

  // The old versions of these refetched the whole track list, with the comment
  // "the list is the only copy of this track, and the player may be holding a
  // separate one for the same id". That is exactly the problem the database
  // removes: there is now one row per track and every view watches it.
  Future<void> _rate(WidgetRef ref, int rating) async {
    await ref
        .read(libraryRepositoryProvider)
        ?.setRating(EntityRef(EntityType.song, song.id), rating: rating);
  }

  Future<void> _toggleFavorite(WidgetRef ref) async {
    await ref
        .read(libraryRepositoryProvider)
        ?.setFavorite(
          EntityRef(EntityType.song, song.id),
          favorite: !song.starred,
        );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final playingId = ref.watch(playerProvider).currentSong?.id;
    final isPlaying = playingId == song.id;
    final downloadedSongIds =
        ref.watch(downloadedSongIdsProvider).valueOrNull ?? const {};
    final downloadingSongIds =
        ref.watch(downloadingSongIdsProvider).valueOrNull ?? const {};
    final isCached = downloadedSongIds.contains(song.id);
    final isDownloading = downloadingSongIds.contains(song.id);

    if (!desktop) {
      return SongContextMenu(
        song: song,
        queue: songs,
        index: index,
        child: ListTile(
          leading: SizedBox(
            width: 28,
            child: Center(
              child: Text(
                '${number ?? song.track ?? index + 1}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          title: Text(
            song.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: isPlaying
                ? TextStyle(color: theme.colorScheme.primary)
                : null,
          ),
          subtitle: song.artistName != null
              ? Text(
                  song.artistName!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                )
              : null,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isDownloading) ...[
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 1.5),
                ),
                const SizedBox(width: 8),
              ] else if (isCached) ...[
                Icon(
                  Icons.offline_pin,
                  size: 14,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
              ],
              Text(
                formatDuration(song.duration),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              FavoriteButton(
                isFavorite: song.starred,
                size: 16,
                onToggle: () => _toggleFavorite(ref),
              ),
            ],
          ),
          onTap: () => _play(context, ref),
        ),
      );
    }

    return SongContextMenu(
      song: song,
      queue: songs,
      index: index,
      child: HoverSurface(
        onTap: () => _play(context, ref),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
          child: Row(
            children: [
              SizedBox(
                width: 32,
                child: isPlaying
                    ? Icon(
                        Icons.volume_up,
                        size: 14,
                        color: theme.colorScheme.primary,
                      )
                    : Text(
                        '${number ?? song.track ?? index + 1}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            song.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: isPlaying
                                  ? theme.colorScheme.primary
                                  : null,
                              fontWeight: isPlaying ? FontWeight.w600 : null,
                            ),
                          ),
                        ),
                        if (isDownloading) ...[
                          const SizedBox(width: 6),
                          const SizedBox(
                            width: 11,
                            height: 11,
                            child: CircularProgressIndicator(strokeWidth: 1.5),
                          ),
                        ] else if (isCached) ...[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.offline_pin,
                            size: 13,
                            color: theme.colorScheme.primary,
                          ),
                        ],
                      ],
                    ),
                    // Only when it differs from the album artist — repeating it on
                    // every row of a single-artist album is noise.
                    if (song.artistName != null &&
                        song.artistName != albumArtist)
                      Text(
                        song.artistName!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              if (genreColumn)
                SizedBox(
                  width: genreWidth,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: GenreChips(
                        genres: song.displayGenres,
                        singleLine: true,
                        size: GenreChipSize.dense,
                      ),
                    ),
                  ),
                ),
              SizedBox(
                width: ratingWidth,
                child: StarRating(
                  rating: song.userRating ?? 0,
                  size: 14,
                  onRatingChanged: (r) => _rate(ref, r),
                ),
              ),
              SizedBox(
                width: 56,
                child: Text(
                  formatDuration(song.duration),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              SizedBox(
                width: 40,
                child: FavoriteButton(
                  isFavorite: song.starred,
                  size: 16,
                  onToggle: () => _toggleFavorite(ref),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// h:mm:ss, or m:ss under an hour.
String formatDuration(int seconds) {
  final d = Duration(seconds: seconds);
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  if (h > 0) {
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
  return '$m:${s.toString().padLeft(2, '0')}';
}
