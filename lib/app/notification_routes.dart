import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'package:flax/app/router.dart';
import 'package:flax/core/logging/app_logger.dart';

const _channel = MethodChannel('com.flax/app');

/// Opens the screen a tapped Android notification is about: Downloads, for the
/// download progress one, which used to open flax on whatever was showing.
///
/// [router] is read on each tap, since it is replaced when a server is added.
void listenForNotificationRoutes(GoRouter Function() router) {
  _channel.setMethodCallHandler((call) async {
    if (call.method != 'openRoute') throw MissingPluginException();
    final route = call.arguments;
    if (route is! String || !isValidRoute(route)) {
      AppLogger.w('Router', 'Notification asked for unknown route "$route"');
      return;
    }
    final current = router();
    if (current.routerDelegate.currentConfiguration.isNotEmpty &&
        current.state.uri.path == route) {
      return;
    }
    // Pushed, so Back returns to the screen that was open.
    current.push(route).ignore();
  });
}
