import 'package:flutter_test/flutter_test.dart';
import 'package:flax/domain/models/play_queue.dart';
import 'package:flax/domain/models/song.dart';
import 'package:flax/features/player/queue_restore_policy.dart';

Song _song(String id) => Song(id: id, serverId: 'srv', title: 'Song $id');

final _songs = [_song('a'), _song('b'), _song('c')];
final _noon = DateTime.utc(2026, 11, 29, 12);

SavedQueue _local({
  String currentId = 'b',
  int positionMs = 60000,
  DateTime? savedAt,
  bool reachedServer = true,
}) => SavedQueue(
  songIds: [for (final s in _songs) s.id],
  currentId: currentId,
  positionMs: positionMs,
  savedAt: savedAt ?? _noon,
  reachedServer: reachedServer,
);

PlayQueue _server({
  String currentId = 'b',
  int positionMs = 60000,
  DateTime? changed,
}) => PlayQueue(
  songs: _songs,
  currentId: currentId,
  positionMs: positionMs,
  changed: changed,
  changedBy: 'flax',
);

void main() {
  test('takes the server queue when nothing is saved here', () {
    final d = chooseRestoredQueue(local: null, server: _server());
    expect(d.takeServer, isTrue);
  });

  test('keeps the queue here when the server has the same place', () {
    final d = chooseRestoredQueue(
      local: _local(positionMs: 65000),
      server: _server(positionMs: 60000),
    );
    expect(d.takeServer, isFalse);
    expect(d.pushLocal, isFalse);
  });

  test('takes a queue another device saved over this one', () {
    final d = chooseRestoredQueue(
      local: _local(),
      server: _server(currentId: 'c', changed: _noon),
    );
    expect(d.takeServer, isTrue);
    expect(d.reason, contains('by flax'));
  });

  test('takes a later place in the same queue from another device', () {
    final d = chooseRestoredQueue(
      local: _local(positionMs: 60000),
      server: _server(positionMs: 180000),
    );
    expect(d.takeServer, isTrue);
  });

  test('keeps and sends a queue saved offline after the server\'s', () {
    // Listened on into the next track with no signal; the server still has
    // the track before.
    final d = chooseRestoredQueue(
      local: _local(currentId: 'c', reachedServer: false),
      server: _server(changed: _noon.subtract(const Duration(minutes: 5))),
    );
    expect(d.takeServer, isFalse);
    expect(d.pushLocal, isTrue);
  });

  test('takes a server queue saved after one that never left here', () {
    final d = chooseRestoredQueue(
      local: _local(currentId: 'c', reachedServer: false),
      server: _server(changed: _noon.add(const Duration(minutes: 5))),
    );
    expect(d.takeServer, isTrue);
  });

  test('keeps and sends an unsent queue when the server gives no time', () {
    final d = chooseRestoredQueue(
      local: _local(currentId: 'c', reachedServer: false),
      server: _server(),
    );
    expect(d.takeServer, isFalse);
    expect(d.pushLocal, isTrue);
  });

  test('describes a place as track, title and position', () {
    expect(describeQueuePlace(_songs, 1, 83000), 'track 2/3 "Song b" at 1:23');
  });
}
