import 'package:flutter_test/flutter_test.dart';
import 'package:flax/features/player/pending_start.dart';

void main() {
  const stream = 'https://music.example.com/rest/stream?id=song-1&t=x';

  test('starts the armed stream at its position, once', () {
    final start = PendingStart()..arm(stream, const Duration(seconds: 83));
    expect(start.take(stream), const Duration(seconds: 83));
    expect(start.isArmed, isFalse);
    // The next load of the same track, a replay, starts from the top.
    expect(start.take(stream), isNull);
  });

  test('leaves other files alone and stays armed for its own', () {
    final start = PendingStart()..arm(stream, const Duration(seconds: 83));
    expect(
      start.take('https://music.example.com/rest/stream?id=song-2'),
      isNull,
    );
    expect(start.take(null), isNull);
    expect(start.isArmed, isTrue);
    expect(start.take(stream), const Duration(seconds: 83));
  });

  test('matches a downloaded file mpv was given as a plain path', () {
    final file = Uri.file('/data/flax/audio/song 1.flac').toString();
    final start = PendingStart()..arm(file, const Duration(minutes: 2));
    expect(
      start.take('/data/flax/audio/song 1.flac'),
      const Duration(minutes: 2),
    );
  });

  test('arming again replaces the earlier start; clearing drops it', () {
    final start = PendingStart()
      ..arm(stream, const Duration(seconds: 10))
      ..arm(stream, const Duration(seconds: 20));
    expect(start.take(stream), const Duration(seconds: 20));

    start
      ..arm(stream, const Duration(seconds: 30))
      ..clear();
    expect(start.take(stream), isNull);
  });

  test('writes the start in seconds to the millisecond', () {
    expect(mpvStartOption(const Duration(milliseconds: 83250)), '83.250');
  });
}
