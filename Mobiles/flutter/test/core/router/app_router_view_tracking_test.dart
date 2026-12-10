// The Faro internals below are the seams Faro's own router tests use to run
// FaroRouterTracker and FaroNavigationObserver without a collector.
// ignore_for_file: implementation_imports
import 'package:faro/src/core/pod.dart';
import 'package:faro/src/faro.dart';
import 'package:faro/src/faro_navigation_observer.dart'
    show navigationObserverDeferralLoggerProvider;
import 'package:faro/src/session/session_activity_kind.dart';
import 'package:faro/src/session/session_manager.dart';
import 'package:faro/src/tracing/faro_span_context.dart';
import 'package:faro/src/user_actions/user_action_lifecycle_signal_channel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_mobile_o11y_demo/bootstrap.dart';
import 'package:flutter_mobile_o11y_demo/core/config/runtime_config.dart';
import 'package:flutter_mobile_o11y_demo/core/config/shared_preferences_provider.dart';
import 'package:flutter_mobile_o11y_demo/core/router/app_router.dart';

/// Records the view events that the tracker and the observers push.
class _RecordingFaro extends Fake implements Faro {
  final List<(String?, String?)> viewChanges = [];

  @override
  void setViewMeta({String? name}) {}

  @override
  void pushEvent(
    String name, {
    Map<String, dynamic>? attributes,
    FaroSpanContext? spanContext,
  }) {
    if (name != 'view_changed') return;
    viewChanges.add((
      attributes?['fromView'] as String?,
      attributes?['toView'] as String?,
    ));
  }

  @override
  bool get enableDataCollection => true;

  // The screens also log through Faro; those calls don't matter here.
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _NoopSessionManager extends Fake implements SessionManager {
  @override
  void checkSession({required SessionActivityKind activity}) {}
}

void main() {
  late Faro originalFaro;
  late _RecordingFaro faro;
  late UserActionLifecycleSignalChannel signalChannel;

  setUp(() {
    originalFaro = Faro();
    faro = _RecordingFaro();
    Faro.instance = faro;
    signalChannel = UserActionLifecycleSignalChannel();
    pod.overrideProvider(sessionManagerProvider, (_) => _NoopSessionManager());
    pod.overrideProvider(
      userActionLifecycleSignalChannelProvider,
      (_) => signalChannel,
    );
    pod.overrideProvider(
      navigationObserverDeferralLoggerProvider,
      (_) => () {},
    );
  });

  tearDown(() {
    Faro.instance = originalFaro;
    pod.removeOverride(sessionManagerProvider);
    pod.removeOverride(userActionLifecycleSignalChannelProvider);
    pod.removeOverride(navigationObserverDeferralLoggerProvider);
    signalChannel.dispose();
  });

  testWidgets(
    'appRouterProvider reports each shell switch, root push and dialog once',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      // The real provider, so the FaroRouterTracker and the Faro observers on
      // both navigators are the ones the app runs with.
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          runtimeConfigProvider.overrideWithValue(
            const RuntimeConfig(
              backendBaseUrl: 'http://localhost:3333',
              faroCollectorUrl: '',
              faroSampleRate: 1.0,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const QuickPizzaApp(),
        ),
      );
      await tester.pumpAndSettle();

      router.go(AppRoutes.about);
      await tester.pumpAndSettle();
      router.go(AppRoutes.debug);
      await tester.pumpAndSettle();
      router.push(AppRoutes.debugConfig);
      await tester.pumpAndSettle();
      router.pop();
      await tester.pumpAndSettle();

      final dialogContext = tester.element(find.byType(Scaffold).last);
      showDialog<void>(
        context: dialogContext,
        routeSettings: const RouteSettings(name: 'crash-confirm'),
        builder: (_) => const AlertDialog(title: Text('Crash?')),
      );
      await tester.pumpAndSettle();
      Navigator.of(dialogContext, rootNavigator: true).pop();
      await tester.pumpAndSettle();

      router.go(AppRoutes.home);
      await tester.pumpAndSettle();

      expect(faro.viewChanges, [
        (null, AppRoutes.home),
        (AppRoutes.home, AppRoutes.about),
        (AppRoutes.about, AppRoutes.debug),
        (AppRoutes.debug, AppRoutes.debugConfig),
        (AppRoutes.debugConfig, AppRoutes.debug),
        (AppRoutes.debug, 'crash-confirm'),
        ('crash-confirm', AppRoutes.debug),
        (AppRoutes.debug, AppRoutes.home),
      ]);
    },
  );
}
