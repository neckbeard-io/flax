import 'package:flutter/material.dart';

import 'package:flax/core/tasks/task.dart';
import 'package:flax/l10n/app_localizations.dart';
import 'package:flax/services/cache/audio_cache_service.dart';
import 'package:flax/services/cache/storage_manager.dart';

/// Asks before a download leaves the device nearly full, for the `confirm` of
/// the cache methods.
///
/// Call it where the download is started. A download works out its size after
/// fetching the track list, by when the screen it came from may be gone, so
/// this holds on to the app's navigator rather than to [context].
ConfirmDownload confirmDownload(BuildContext context) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final messenger = ScaffoldMessenger.maybeOf(context);
  return (space) async {
    if (!navigator.mounted) return false;
    // It says the download has begun.
    messenger?.hideCurrentSnackBar();
    return await showDialog<bool>(
          context: navigator.context,
          builder: (_) => DownloadSpaceDialog(space: space),
        ) ??
        false;
  };
}

class DownloadSpaceDialog extends StatelessWidget {
  const DownloadSpaceDialog({super.key, required this.space});

  final DownloadSpace space;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final size = formatBytes(space.neededBytes);

    if (!space.fits) {
      final usable = formatBytes(space.usableBytes);
      return AlertDialog(
        title: Text(l10n?.downloadTooBigTitle ?? 'Not enough storage'),
        content: Text(
          l10n?.downloadTooBigBody(size, usable) ??
              'This download needs $size, and flax can use $usable. Free up '
                  'some space and try again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(MaterialLocalizations.of(context).okButtonLabel),
          ),
        ],
      );
    }

    final percent = (space.usedFractionAfter * 100).ceil().clamp(0, 100);
    return AlertDialog(
      title: Text(l10n?.downloadTightTitle ?? 'Storage almost full'),
      content: Text(
        l10n?.downloadTightBody(size, percent) ??
            'This download needs $size and would leave your storage '
                '$percent% full.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n?.cancel ?? 'Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(l10n?.downloadAnyway ?? 'Download anyway'),
        ),
      ],
    );
  }
}
