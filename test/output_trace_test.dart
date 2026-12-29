import 'package:flutter_test/flutter_test.dart';

import 'package:flax/services/audio_devices/audio_device.dart';
import 'package:flax/shared/audio/eq_filter.dart';
import 'package:flax/shared/audio/output_trace.dart';

/// The playback trace's lines about the output and its EQ (#226).
void main() {
  const dac = AudioEndpoint(
    id: 'coreaudio/USB-DAC',
    name: 'USB DAC   ',
    type: AudioDeviceType.usbDac,
  );

  test('names the output, without the padding some DACs add', () {
    expect(
      describeOutputDetected(dac),
      'output detected: USB DAC (usb_dac, coreaudio/USB-DAC)',
    );
    expect(
      describeOutputSwitch(dac, 'Harman'),
      'output is now USB DAC, applying EQ profile "Harman"',
    );
    expect(
      describeOutputSwitch(dac, null),
      'output is now USB DAC, no EQ profile applied',
    );
  });

  test('sums up the EQ written', () {
    expect(
      describeEqWrite(
        engine: EqEngine.parametric,
        active: true,
        gainsDb: [-6.24, 0, 4],
        outputGainDb: -7,
        playing: true,
      ),
      'parametric on, cut -6.2 dB, boost +4.0 dB, output gain -7.0 dB, '
      'while playing',
    );
    expect(
      describeEqWrite(
        engine: EqEngine.graphic,
        active: false,
        gainsDb: [0, 0, 0],
        outputGainDb: -0.0,
        playing: false,
      ),
      'graphic off, output gain 0 dB, while paused',
    );
  });

  group('EqWriteTrace', () {
    late DateTime now;
    late List<String> lines;
    late EqWriteTrace trace;

    setUp(() {
      now = DateTime(2026, 1, 1, 9, 30);
      lines = [];
      trace = EqWriteTrace(lines.add, now: () => now);
    });

    testWidgets('a drag leaves a few lines and where it ended', (tester) async {
      for (var i = 1; i <= 100; i++) {
        trace.written('$i');
        now = now.add(const Duration(milliseconds: 20));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(lines, ['EQ written: 1', 'EQ written: 2', 'EQ written: 3']);

      await tester.pump(trace.quiet);
      expect(lines.skip(3), [
        'EQ written 97 more times, last at 09:30:01.980: 100',
      ]);
    });

    test('writes apart are each recorded at once', () {
      for (var i = 1; i <= 5; i++) {
        trace.written('$i');
        now = now.add(trace.quiet);
      }
      expect(lines, [for (var i = 1; i <= 5; i++) 'EQ written: $i']);
    });

    test('a held write is recorded on flush, once', () {
      for (var i = 1; i <= 4; i++) {
        trace.written('$i');
      }
      trace.flush();
      trace.flush();
      expect(lines, hasLength(4));
      expect(lines.last, endsWith(': 4'));
    });
  });
}
