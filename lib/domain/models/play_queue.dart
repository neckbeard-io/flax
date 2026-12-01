import 'package:flax/domain/models/song.dart';

class PlayQueue {
  final List<Song> songs;
  final String? currentId;
  final int positionMs;

  /// When the server last had this queue saved, if it says.
  final DateTime? changed;

  /// The client that saved it (the `c` it sent), if the server says.
  final String? changedBy;

  const PlayQueue({
    required this.songs,
    this.currentId,
    this.positionMs = 0,
    this.changed,
    this.changedBy,
  });

  int get currentIndex {
    if (currentId == null) return 0;
    final idx = songs.indexWhere((s) => s.id == currentId);
    return idx >= 0 ? idx : 0;
  }
}
