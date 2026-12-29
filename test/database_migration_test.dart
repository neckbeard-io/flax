import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flax/services/audio_devices/audio_device.dart';
import 'package:flax/services/audio_devices/audio_device_dao.dart';
import 'package:flax/services/database/database.dart';
import 'package:flax/shared/audio/eq_filter.dart';

/// Schema upgrades that were interrupted partway.
///
/// Drift stores the new schema version only after every step has run, outside
/// a transaction. A launch killed in between leaves the added columns at the
/// old version, and the next launch has to run the same steps over them —
/// which once failed on `duplicate column name: genres_json` and kept the
/// database from ever opening again.
void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('flax_migration_');
    file = File('${dir.path}/flax_library.sqlite');
  });

  tearDown(() => dir.deleteSync(recursive: true));

  /// Creates the current schema, then runs [statements] against it.
  Future<void> createCurrentSchema(List<String> statements) async {
    final db = FlaxDatabase(NativeDatabase(file));
    for (final statement in statements) {
      await db.customStatement(statement);
    }
    await db.close();
  }

  Future<Set<String>> columnsOf(FlaxDatabase db, String table) async => {
    for (final row
        in await db
            .customSelect("SELECT name FROM pragma_table_info('$table')")
            .get())
      row.read<String>('name'),
  };

  test('reopens a v3 database whose v4 upgrade stopped halfway', () async {
    // The state a killed upgrade leaves: albums got genres_json, songs did
    // not, and nothing past v3 was recorded.
    await createCurrentSchema([
      'ALTER TABLE songs DROP COLUMN genres_json',
      'ALTER TABLE albums DROP COLUMN release_types_json',
      'ALTER TABLE albums DROP COLUMN is_compilation',
      'PRAGMA user_version = 3',
    ]);

    final db = FlaxDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db.select(db.albums).get();
    await db.select(db.songs).get();

    final version = await db.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, 7);
    expect(
      await columnsOf(db, 'albums'),
      containsAll(['genres_json', 'release_types_json', 'is_compilation']),
    );
    expect(await columnsOf(db, 'songs'), contains('genres_json'));
  });

  test('reruns every step over a schema that is already complete', () async {
    await createCurrentSchema(['PRAGMA user_version = 1']);

    final db = FlaxDatabase(NativeDatabase(file));
    await db.select(db.artists).get();
    await db.select(db.pendingScrobbles).get();
    await db.select(db.audioDevices).get();
    await db.close();
  });

  test('adds the audio device tables to a v5 database', () async {
    await createCurrentSchema([
      'DROP TABLE device_eq_profiles',
      'DROP TABLE audio_devices',
      'PRAGMA user_version = 5',
    ]);

    final db = FlaxDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db.select(db.audioDevices).get();
    await db.select(db.deviceEqProfiles).get();

    expect(
      await columnsOf(db, 'audio_devices'),
      containsAll([
        'device_id',
        'device_name',
        'device_type',
        'first_seen_at',
        'last_seen_at',
        'default_profile_id',
      ]),
    );
  });

  // One USB DAC without a serial number, saved once per port (#227).
  group('merges a DAC saved once per port', () {
    const dac = 'coreaudio/AppleUSBAudioEngine:Schiit Audio:Schiit Modi 3';
    const portA = '$dac:2111100:1';
    const portB = '$dac:1154140:1';
    const merged = '$dac::1';

    final flat = EqChain.flat(EqEngine.parametric);
    final rock = flat.copyWith(
      presetName: 'Rock',
      preampGain: -3,
      eqEnabled: true,
    );
    final pop = rock.copyWith(presetName: 'Pop', preampGain: -5);

    /// Saves devices as v6 did, under ids [AudioDeviceDao] is handed as is,
    /// then reopens the file so the upgrade runs.
    Future<AudioDeviceDao> upgraded(
      Future<void> Function(AudioDeviceDao dao) save, {
      int from = 6,
    }) async {
      final old = FlaxDatabase(NativeDatabase(file));
      await save(AudioDeviceDao(old));
      await old.customStatement('PRAGMA user_version = $from');
      await old.close();

      final db = FlaxDatabase(NativeDatabase(file));
      addTearDown(db.close);
      expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
      return AudioDeviceDao(db);
    }

    Future<DeviceEqProfile> save(
      AudioDeviceDao dao,
      String id,
      DateTime seen,
      EqChain chain, {
      bool makeDefault = true,
    }) async {
      await dao.recordSeen(
        AudioEndpoint(id: id, name: 'Modi', type: AudioDeviceType.usbDac),
        seen,
      );
      return dao.insertProfile(
        id,
        chain.presetName!,
        chain,
        makeDefault: makeDefault,
        now: seen,
      );
    }

    test('different profiles are all kept', () async {
      late DeviceEqProfile a, b;
      final dao = await upgraded((dao) async {
        a = await save(dao, portA, DateTime(2026, 1), rock);
        b = await save(dao, portB, DateTime(2026, 2), pop);
        await dao.setAutoSwitch(portB, false);
      });

      expect(await dao.deviceCount(), 1);
      final device = (await dao.device(merged))!;
      expect(device.defaultProfileId, b.id, reason: 'the latest port wins');
      expect(device.autoSwitch, isFalse);
      expect(device.type, AudioDeviceType.usbDac);
      expect(device.firstSeenAt, DateTime(2026, 1));
      expect(device.lastSeenAt, DateTime(2026, 2));

      final profiles = await dao.profilesFor(merged);
      expect(profiles.map((p) => p.id), [a.id, b.id]);
      expect(profiles.map((p) => p.isDeviceDefault), [false, true]);
      expect(profiles.map((p) => p.chain), [rock, pop]);
    });

    test('an identical profile is kept once', () async {
      late DeviceEqProfile b;
      final dao = await upgraded((dao) async {
        await save(dao, portA, DateTime(2026, 1), rock);
        b = await save(dao, portB, DateTime(2026, 2), rock);
      });

      final profile = (await dao.profilesFor(merged)).single;
      expect(profile.id, b.id);
      expect(profile.isDeviceDefault, isTrue);
    });

    test("the latest port's custom name wins, or else any other's", () async {
      final both = await upgraded((dao) async {
        await save(dao, portA, DateTime(2026, 1), rock);
        await dao.renameDevice(portA, 'Old');
        await save(dao, portB, DateTime(2026, 2), rock);
        await dao.renameDevice(portB, 'Desk');
      });
      expect((await both.device(merged))!.customName, 'Desk');
      await both.deleteDevice(merged);

      final one = await upgraded((dao) async {
        await save(dao, portA, DateTime(2026, 1), rock);
        await dao.renameDevice(portA, 'Old');
        await save(dao, portB, DateTime(2026, 2), rock);
      });
      expect((await one.device(merged))!.customName, 'Old');
    });

    test('a DAC seen on one port only keeps everything', () async {
      late DeviceEqProfile a;
      final dao = await upgraded((dao) async {
        a = await save(dao, portA, DateTime(2026, 1), rock);
      });
      expect((await dao.device(merged))!.defaultProfileId, a.id);
      expect((await dao.profilesFor(merged)).single.chain, rock);
      expect(await dao.device(portA), isNull);
    });

    test('other devices are left alone', () async {
      const others = [
        'coreaudio/BuiltInSpeakerDevice',
        '$dac:SN0042:1',
        '$dac:SN0043:1',
      ];
      final dao = await upgraded((dao) async {
        for (final id in others) {
          await save(dao, id, DateTime(2026, 1), rock);
        }
      });
      expect(await dao.deviceCount(), others.length);
      for (final id in others) {
        expect((await dao.profilesFor(id)).single.isDeviceDefault, isTrue);
      }
    });

    test('runs again over its own result, and from an older version', () async {
      final once = await upgraded((dao) async {
        await save(dao, portA, DateTime(2026, 1), rock);
        await save(dao, portB, DateTime(2026, 2), pop);
      });
      final before = await once.profilesFor(merged);

      final twice = await upgraded((_) async {}, from: 1);
      expect(await twice.deviceCount(), 1);
      expect(
        (await twice.profilesFor(merged)).map((p) => (p.id, p.isDeviceDefault)),
        before.map((p) => (p.id, p.isDeviceDefault)),
      );
    });

    test('folds in a port an older flax added after the merge', () async {
      late DeviceEqProfile added;
      final dao = await upgraded((dao) async {
        await save(dao, merged, DateTime(2026, 1), rock);
        added = await save(dao, portA, DateTime(2026, 2), pop);
        // Alike on two entries, and the merged one is the older.
        await dao.insertProfile(merged, 'Pop too', pop);
      });
      expect(await dao.deviceCount(), 1);
      expect((await dao.device(merged))!.defaultProfileId, added.id);
      expect((await dao.profilesFor(merged)).map((p) => p.chain), [rock, pop]);
    });
  });
}
