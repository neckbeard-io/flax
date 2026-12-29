import 'package:collection/collection.dart';
import 'package:drift/drift.dart';

import 'package:flax/services/audio_devices/audio_device.dart';

/// Moves saved devices onto their [stableAudioDeviceId], merging the entries
/// one USB DAC got for each port it was plugged into. Issue #227.
///
/// The most recently used entry decides the name, auto-switch and default
/// profile. The others' profiles are added to it, except those that sound the
/// same as one already there.
///
/// Part of a schema upgrade, so it is written in SQL over the columns of that
/// version: drift's own queries would ask for columns later versions add.
Future<void> mergePortDuplicates(DatabaseConnectionUser db) {
  return db.transaction(() async {
    final devices = await db
        .customSelect(
          'SELECT * FROM audio_devices ORDER BY last_seen_at DESC, rowid DESC',
        )
        .get();
    final byStableId = groupBy(
      devices.map((row) => row.data),
      (d) => stableAudioDeviceId(d['device_id'] as String),
    );
    for (final MapEntry(key: stableId, value: entries) in byStableId.entries) {
      if (entries.every((d) => d['device_id'] == stableId)) continue;
      await _merge(db, stableId, entries);
    }
  });
}

/// [entries] are one device's, most recently used first.
Future<void> _merge(
  DatabaseConnectionUser db,
  String stableId,
  List<Map<String, Object?>> entries,
) async {
  final kept = <String>[];
  final dropped = <String>[];
  final chains = <EqChain>{};
  String? defaultId;
  for (final entry in entries) {
    final rows = await db
        .customSelect(
          'SELECT * FROM device_eq_profiles WHERE device_id = ? '
          'ORDER BY created_at, profile_name',
          variables: [Variable.withString(entry['device_id'] as String)],
        )
        .get();
    // Compared with the entries before this one only: two profiles alike on
    // one device were made that way.
    final added = <String>[];
    final addedChains = <EqChain>[];
    for (final row in rows) {
      final id = row.read<String>('id');
      final chain = _chainOf(row.data);
      if (chain != null && chains.contains(chain)) {
        dropped.add(id);
        continue;
      }
      added.add(id);
      if (chain != null) addedChains.add(chain);
    }
    kept.addAll(added);
    chains.addAll(addedChains);
    // Settled by the first entry that has a profile. One that names none of
    // its own falls back to its oldest.
    defaultId ??= added.contains(entry['default_profile_id'])
        ? entry['default_profile_id'] as String
        : added.firstOrNull;
  }

  final latest = entries.first;
  final values = [
    latest['device_name'],
    // A name given on another port is still the user's name for it.
    entries.map((d) => d['custom_name']).nonNulls.firstOrNull,
    latest['device_type'],
    entries.map((d) => d['first_seen_at'] as int).min,
    latest['last_seen_at'],
    defaultId,
    latest['auto_switch'],
    stableId,
  ];
  // The merged entry exists before profiles move to it and the old ones go
  // only after, so this holds with foreign keys on or off. It is there already
  // when an older flax ran in between and added ports again.
  await db.customStatement(
    entries.any((d) => d['device_id'] == stableId)
        ? 'UPDATE audio_devices SET device_name = ?, custom_name = ?, '
              'device_type = ?, first_seen_at = ?, last_seen_at = ?, '
              'default_profile_id = ?, auto_switch = ? WHERE device_id = ?'
        : 'INSERT INTO audio_devices (device_name, custom_name, device_type, '
              'first_seen_at, last_seen_at, default_profile_id, auto_switch, '
              'device_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
    values,
  );
  for (final id in kept) {
    await db.customStatement(
      'UPDATE device_eq_profiles SET device_id = ? WHERE id = ?',
      [stableId, id],
    );
  }
  for (final id in dropped) {
    await db.customStatement('DELETE FROM device_eq_profiles WHERE id = ?', [
      id,
    ]);
  }
  for (final entry in entries) {
    final deviceId = entry['device_id'];
    if (deviceId == stableId) continue;
    await db.customStatement('DELETE FROM audio_devices WHERE device_id = ?', [
      deviceId,
    ]);
  }
}

/// Null when it cannot be read, which matches no other, so it is kept.
EqChain? _chainOf(Map<String, Object?> profile) {
  try {
    return EqChain.fromStored(
      engine: profile['engine'] as String,
      presetName: profile['preset_name'] as String?,
      bandGainsJson: profile['band_gains_json'] as String,
      autoEqProfileJson: profile['auto_eq_profile_json'] as String?,
      preampGain: (profile['preamp_gain'] as num).toDouble(),
      eqEnabled: profile['eq_enabled'] == 1,
    );
  } catch (_) {
    return null;
  }
}
