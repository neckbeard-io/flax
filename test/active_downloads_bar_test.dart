import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:flax/app/notification_routes.dart';
import 'package:flax/app/router.dart';
import 'package:flax/core/providers/server_provider.dart';
import 'package:flax/core/tasks/task.dart';
import 'package:flax/core/tasks/task_registry.dart';
import 'package:flax/domain/models/server.dart';
import 'package:flax/features/library/downloads_screen.dart';
import 'package:flax/l10n/app_localizations.dart';
import 'package:flax/shared/widgets/active_downloads_bar.dart';

Task _task(
  String id, {
  TaskKind kind = TaskKind.audioDownload,
  int done = 0,
  int? total,
  int bytes = 0,
  int? bytesTotal,
  double? rate,
}) => Task(
  id: id,
  label: 'Caching "The Never Ending Way of ORwarriOR" $id',
  kind: kind,
  state: TaskState.running,
  itemsDone: done,
  itemsTotal: total,
  bytesDone: bytes,
  bytesTotal: bytesTotal,
  ratePerSecond: rate,
);

class _FakeServers extends ServerListNotifier {
  _FakeServers() {
    state = const [
      Server(
        id: 'srv',
        name: 'Test',
        url: 'http://localhost:4533',
        username: 'u',
        tokenHash: 't',
        salt: 's',
        isActive: true,
      ),
    ];
  }
}

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  Future<void> pumpView(
    WidgetTester tester,
    List<Task> tasks, {
    Locale? locale,
    VoidCallback? onTap,
  }) async {
    _phone(tester);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          bottomNavigationBar: ActiveDownloadsBarView(
            tasks: tasks,
            onTap: onTap,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  double? fraction(WidgetTester tester) => tester
      .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
      .value;

  testWidgets('one download: its name, count and speed, on a phone', (
    tester,
  ) async {
    var taps = 0;
    await pumpView(tester, [
      _task('1', done: 3, total: 11, bytes: 25, bytesTotal: 100, rate: 2500000),
    ], onTap: () => taps++);

    expect(find.textContaining('ORwarriOR'), findsOneWidget);
    expect(find.text('3/11 · 2.5 MB/s'), findsOneWidget);
    expect(fraction(tester), 0.25);

    final bar = tester.getRect(find.byType(ActiveDownloadsBarView));
    expect(bar.right, lessThanOrEqualTo(390));
    expect(bar.height, greaterThanOrEqualTo(48));
    await tester.tap(find.byType(ActiveDownloadsBarView));
    expect(taps, 1);
  });

  testWidgets('several downloads add up, leaving other work out', (
    tester,
  ) async {
    await pumpView(tester, [
      _task('1', done: 1, total: 4),
      _task('2', done: 3, total: 4),
      _task('3', kind: TaskKind.metadataCrawl, done: 0, total: 5000),
    ]);

    expect(find.text('2 downloads running'), findsOneWidget);
    expect(find.text('4/8'), findsOneWidget);
    expect(fraction(tester), 0.5);
  });

  testWidgets('fits a phone in German', (tester) async {
    await pumpView(tester, [
      _task('1', done: 111, total: 1444, rate: 112500000),
      _task('2', done: 1, total: 14, rate: 112500000),
    ], locale: const Locale('de'));

    expect(find.text('2 Downloads laufen'), findsOneWidget);
  });

  testWidgets('nothing running takes no room', (tester) async {
    await pumpView(tester, const []);

    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  group('in the app', () {
    late ProviderContainer container;

    Future<GoRouter> pumpApp(WidgetTester tester, {Size? size}) async {
      _phone(tester);
      if (size != null) tester.view.physicalSize = size;
      container = ProviderContainer(
        overrides: [
          serverListProvider.overrideWith((ref) => _FakeServers()),
          activeTasksProvider.overrideWithValue([
            _task('1', done: 1, total: 11),
          ]),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(routerProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      return router;
    }

    // Explicit pumps: the screens fetch from a server that is not there.
    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
    }

    testWidgets('on every screen, and opens Downloads', (tester) async {
      final router = await pumpApp(tester);
      for (final route in ['/albums', '/albums/x', '/artists/x', '/settings']) {
        router.go(route);
        await settle(tester);
        expect(find.byType(ActiveDownloadsBar), findsOneWidget, reason: route);
      }

      await tester.tap(find.byType(ActiveDownloadsBar));
      await settle(tester);

      expect(find.byType(DownloadsScreen), findsOneWidget);
      expect(find.byType(ActiveDownloadsBar), findsNothing);
    });

    testWidgets('stays out of the way of the sidebar, which has its own', (
      tester,
    ) async {
      await pumpApp(tester, size: const Size(1280, 800));

      expect(find.byType(ActiveDownloadsBar), findsNothing);
    });

    testWidgets('a tapped notification opens Downloads once', (tester) async {
      final router = await pumpApp(tester);
      listenForNotificationRoutes(() => router);
      const channel = MethodChannel('com.flax/app');
      addTearDown(() => channel.setMethodCallHandler(null));

      Future<void> tap(String route) async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall('openRoute', route)),
          (_) {},
        );
        await settle(tester);
      }

      await tap('/no-such-screen');
      expect(find.byType(DownloadsScreen), findsNothing);

      await tap('/downloads');
      await tap('/downloads');
      expect(find.byType(DownloadsScreen), findsOneWidget);

      router.pop();
      await settle(tester);
      expect(find.byType(DownloadsScreen), findsNothing);
    });
  });
}
