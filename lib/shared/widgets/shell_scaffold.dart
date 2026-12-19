import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flax/app/nav_destinations.dart';
import 'package:flax/features/player/mini_player.dart';
import 'package:flax/features/player/now_playing_panels.dart';
import 'package:flax/shared/widgets/active_downloads_bar.dart';
import 'package:flax/shared/widgets/desktop_sidebar.dart';

import 'package:flax/services/updater/update_provider.dart';

import 'package:flax/shared/widgets/server_migration_banner.dart';

/// Below this width the sidebar is dropped for the bottom bar even on desktop —
/// a 220px rail out of a narrow window leaves too little for content.
const _sidebarMinWidth = 700.0;

class ShellScaffold extends ConsumerWidget {
  final Widget child;
  const ShellScaffold({super.key, required this.child});

  /// Routes that take the whole window, with no navigation chrome around them.
  ///
  /// Only the phone now-playing screen: it is a full-bleed cover with its own
  /// transport and its own way out, so a mini player repeating the transport
  /// and a nav bar under it would be two of everything. At panel widths it is
  /// an ordinary screen and keeps the shell.
  static bool isImmersiveRoute(String location, double width) =>
      location == '/now-playing' && !NowPlayingLayout.fitsAt(width);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final location = GoRouterState.of(context).uri.path;
    final index = navIndexForLocation(location);
    final width = MediaQuery.of(context).size.width;
    final wideEnough = width >= _sidebarMinWidth;
    final useSidebar = wideEnough;
    final immersive = isImmersiveRoute(location, width);
    final isUpdateAvailable = ref.watch(
      updateNotifierProvider.select((s) => s.isUpdateAvailable),
    );

    if (immersive) return child;

    final content = Row(
      children: [
        if (useSidebar) const DesktopSidebar(),
        Expanded(
          child: Column(
            children: [
              const ServerMigrationBanner(),
              Expanded(child: child),
            ],
          ),
        ),
      ],
    );

    final bottomBar = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // The sidebar has its own indicator, and Downloads shows the same
        // progress in full.
        if (!useSidebar && location != '/downloads') const ActiveDownloadsBar(),
        const MiniPlayer(),
        // With the sidebar showing, the destinations live there; keeping the
        // bottom bar too would duplicate them.
        if (!useSidebar)
          NavigationBar(
            height: 56,
            labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
            selectedIndex: index,
            destinations: [
              for (final d in mobileNavDestinations)
                NavigationDestination(
                  icon: (d.path == '/settings' && isUpdateAvailable)
                      ? Badge(child: Icon(d.icon))
                      : Icon(d.icon),
                  selectedIcon: (d.path == '/settings' && isUpdateAvailable)
                      ? Badge(child: Icon(d.selectedIcon))
                      : Icon(d.selectedIcon),
                  label: d.barLabel(context),
                ),
            ],
            onDestinationSelected: (i) =>
                context.go(mobileNavDestinations[i].path),
          ),
      ],
    );

    // An Android tablet is wide enough for the sidebar, and there nothing
    // keeps clear of the system bars on its own: the NavigationBar that pads
    // for the gesture bar on a phone is gone, and Scaffold strips the bottom
    // inset from the body. Settings and the mini player sat under the
    // navigation bar. Desktop windows have no insets, so this costs them
    // nothing.
    return Scaffold(
      body: useSidebar ? SafeArea(bottom: false, child: content) : content,
      bottomNavigationBar: useSidebar
          ? SafeArea(top: false, child: bottomBar)
          : bottomBar,
    );
  }
}
