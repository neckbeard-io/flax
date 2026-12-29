import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:flax/features/player/paused_eq_refresh.dart';

void main() {
  late StreamController<void> completed;
  late int seeks;

  setUp(() {
    completed = StreamController<void>.broadcast(sync: true);
    seeks = 0;
  });
  tearDown(() => completed.close());

  Future<void> start(
    PausedEqRefresh refresh, {
    Future<void> Function()? onSeek,
  }) => refresh.beforePlaying(
    seekToCurrent: () async {
      seeks++;
      await onSeek?.call();
    },
    seekCompleted: completed.stream,
  );

  test('an EQ change while paused refreshes the buffer once', () async {
    final refresh = PausedEqRefresh();
    refresh.eqChanging(playing: false);
    refresh.eqChanging(playing: false);

    await start(refresh, onSeek: () async => completed.add(null));
    await start(refresh);

    expect(seeks, 1);
  });

  test('playback waits for the seek to finish', () async {
    final refresh = PausedEqRefresh(timeout: const Duration(seconds: 5));
    refresh.eqChanging(playing: false);

    var started = false;
    final starting = start(refresh).then((_) => started = true);
    await pumpEventQueue();
    expect(started, isFalse);

    completed.add(null);
    await starting;
    expect(started, isTrue);
  });

  test('a change while playing needs no refresh', () async {
    final refresh = PausedEqRefresh()..eqChanging(playing: true);
    await start(refresh);
    expect(seeks, 0);
  });

  test('loading another track makes the refresh unnecessary', () async {
    final refresh = PausedEqRefresh()
      ..eqChanging(playing: false)
      ..bufferDropped();
    await start(refresh);
    expect(seeks, 0);
  });

  test('a stream that cannot seek still plays', () async {
    final refresh = PausedEqRefresh(timeout: const Duration(milliseconds: 1))
      ..eqChanging(playing: false);
    await start(refresh);
    expect(seeks, 1);
  });

  test('a failed seek still plays', () async {
    final refresh = PausedEqRefresh()..eqChanging(playing: false);
    await start(refresh, onSeek: () async => throw StateError('no file'));
    expect(seeks, 1);
    expect(refresh.isStale, isFalse);
  });
}
