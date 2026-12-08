import 'package:flax/domain/models/play_queue.dart';
import 'package:flax/domain/models/song.dart';

/// The queue this device last saved, as the restore weighs it against the
/// server's.
class SavedQueue {
  const SavedQueue({
    required this.songIds,
    required this.currentId,
    required this.positionMs,
    required this.savedAt,
    required this.reachedServer,
  });

  final List<String> songIds;
  final String? currentId;
  final int positionMs;

  /// When it was saved. Null for a queue saved before flax recorded it.
  final DateTime? savedAt;

  /// Whether that same save also reached the server. Saves made offline, or
  /// cut off as the app closed, stay on this device only.
  final bool reachedServer;
}

/// Which queue a launch resumes, and why, for the playback trace.
class QueueRestoreDecision {
  const QueueRestoreDecision._(this.takeServer, this.pushLocal, this.reason);

  /// Load the server's queue in place of this device's.
  final bool takeServer;

  /// Keep this device's queue and save it to the server, which is behind.
  final bool pushLocal;

  final String reason;
}

/// Positions closer than this are the same place in a track: the server's
/// copy trails this device's by up to one save interval.
const _samePlace = Duration(seconds: 15);

/// Chooses between this device's saved queue and the server's, newest first.
///
/// The server's queue used to win whenever its current track differed. A
/// queue saved while offline never reaches the server, so the next launch
/// with a signal went back to wherever the server had last heard of, and
/// playback resumed somewhere it had already been.
///
/// Now this device's queue is set aside only for one saved after it:
/// - this device's last save reached the server, and the server holds
///   something else, so another device saved over it since;
/// - or this device's last save never reached the server, and the server's
///   was saved later than it.
QueueRestoreDecision chooseRestoredQueue({
  required SavedQueue? local,
  required PlayQueue server,
}) {
  final by = server.changedBy == null ? '' : ' by ${server.changedBy}';
  if (local == null) {
    return const QueueRestoreDecision._(
      true,
      false,
      'nothing saved on this device',
    );
  }
  final sameQueue =
      local.currentId == server.currentId &&
      _sameIds(local.songIds, [for (final s in server.songs) s.id]);
  final samePlace =
      (local.positionMs - server.positionMs).abs() < _samePlace.inMilliseconds;
  if (sameQueue && samePlace && local.reachedServer) {
    return const QueueRestoreDecision._(
      false,
      false,
      'the server has the same queue',
    );
  }
  if (local.reachedServer) {
    return QueueRestoreDecision._(
      true,
      false,
      'saved$by after this device last saved',
    );
  }
  final savedAt = local.savedAt;
  final changed = server.changed;
  if (savedAt != null && changed != null && changed.isAfter(savedAt)) {
    return QueueRestoreDecision._(
      true,
      false,
      'saved$by after this device\'s unsent queue',
    );
  }
  return QueueRestoreDecision._(
    false,
    true,
    changed == null
        ? 'this device\'s queue never reached the server'
        : 'this device\'s unsent queue is newer',
  );
}

bool _sameIds(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// A queue's place for the playback trace: track, title and position.
String describeQueuePlace(List<Song> songs, int index, int positionMs) {
  if (songs.isEmpty) return 'an empty queue';
  final i = index.clamp(0, songs.length - 1);
  return 'track ${i + 1}/${songs.length} "${songs[i].title}" '
      'at ${formatTracePosition(Duration(milliseconds: positionMs))}';
}

/// m:ss, as the trace writes positions.
String formatTracePosition(Duration d) {
  final minutes = d.inMinutes;
  final seconds = (d.inSeconds % 60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}
