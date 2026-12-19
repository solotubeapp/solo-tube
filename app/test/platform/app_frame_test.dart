import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/app_frame.dart';
import 'package:solo_tube/core/orientation.dart';
import 'package:solo_tube/core/platform/browser_fullscreen.dart';
import 'package:solo_tube/core/platform/screen_size.dart';

/// What the page inside the frame sees.
class _Seen {
  Size? size;
  EdgeInsets? padding;
  FrameInfo? info;
}

void main() {
  tearDown(() {
    AppFrame.fullWindow.reset();
    AppFrame.modals.reset();
    AppOrientation.videoFullscreen.value = false;
  });

  /// Pumps a page in the frame: a [window] on a screen whose shortest side is [screen].
  Future<_Seen> pumpFrame(
    WidgetTester t,
    Size window, {
    double? screen,
    EdgeInsets padding = EdgeInsets.zero,
    GlobalKey<NavigatorState>? navigator,
    Widget? page,
  }) async {
    t.view.physicalSize = window;
    t.view.devicePixelRatio = 1;
    t.view.padding = FakeViewPadding(left: padding.left, top: padding.top, right: padding.right, bottom: padding.bottom);
    addTearDown(t.view.reset);
    final seen = _Seen();
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        navigatorObservers: [FrameModalObserver()],
        builder: (context, child) => AppFrame(dark: true, screenShortestSide: screen, child: child!),
        home: Builder(
          builder: (context) {
            seen
              ..size = MediaQuery.sizeOf(context)
              ..padding = MediaQuery.paddingOf(context)
              ..info = FrameInfo.of(context);
            return page ?? const Scaffold(key: ValueKey('page'), body: SizedBox.expand());
          },
        ),
      ),
    );
    await t.pump(); // deferred notifications
    return seen;
  }

  double pageWidth(WidgetTester t) => t.getSize(find.byKey(const ValueKey('page'))).width;

  group('form factor', () {
    test('comes from the screen, not the window', () {
      expect(AppFrame.formFactorFor(screenShortestSide: 390, window: const Size(844, 390)), FormFactor.phone);
      expect(AppFrame.formFactorFor(screenShortestSide: 820, window: const Size(1180, 540)), FormFactor.tablet);
      expect(AppFrame.formFactorFor(screenShortestSide: 820, window: const Size(320, 1180)), FormFactor.tablet);
    });

    test('falls back to the window when the screen is unknown', () {
      expect(AppFrame.formFactorFor(screenShortestSide: null, window: const Size(390, 844)), FormFactor.phone);
      expect(AppFrame.formFactorFor(screenShortestSide: null, window: const Size(1024, 768)), FormFactor.tablet);
    });

    testWidgets('the native screen size comes from the display', (t) async {
      t.view.display.size = const Size(1170, 2532);
      t.view.display.devicePixelRatio = 3;
      addTearDown(t.view.display.reset);
      double? side;
      await t.pumpWidget(
        Builder(
          builder: (context) {
            side = screenShortestSide(context);
            return const SizedBox();
          },
        ),
      );
      expect(side, 390);
    });

    test('outside a browser there is no browser fullscreen to follow', () {
      expect(browserFullscreenSupported(), isFalse);
      var exits = 0;
      final stop = onBrowserFullscreenExit(() => exits++);
      stop();
      expect(exits, 0);
    });

    testWidgets('an unknown display size means no answer', (t) async {
      t.view.display.size = Size.zero;
      addTearDown(t.view.display.reset);
      double? side = 1;
      await t.pumpWidget(
        Builder(
          builder: (context) {
            side = screenShortestSide(context);
            return const SizedBox();
          },
        ),
      );
      expect(side, isNull);
    });
  });

  group('column width', () {
    test('phones: at most 480, the whole window when a page asks for it held sideways', () {
      const sideways = Size(844, 390);
      expect(AppFrame.columnWidthFor(const Size(390, 844), FormFactor.phone, FullWindow.never), 390);
      expect(AppFrame.columnWidthFor(sideways, FormFactor.phone, FullWindow.never), AppFrame.phoneMaxWidth);
      expect(AppFrame.columnWidthFor(sideways, FormFactor.phone, FullWindow.phoneLandscape), 844);
      expect(AppFrame.columnWidthFor(const Size(390, 844), FormFactor.phone, FullWindow.phoneLandscape), 390);
      expect(AppFrame.columnWidthFor(sideways, FormFactor.phone, FullWindow.always), 844);
    });

    test('tablets: at most 840, never the whole window by turning sideways alone', () {
      expect(AppFrame.columnWidthFor(const Size(820, 1180), FormFactor.tablet, FullWindow.never), 820);
      expect(AppFrame.columnWidthFor(const Size(1180, 820), FormFactor.tablet, FullWindow.never), AppFrame.tabletMaxWidth);
      expect(AppFrame.columnWidthFor(const Size(1180, 820), FormFactor.tablet, FullWindow.phoneLandscape), AppFrame.tabletMaxWidth);
      expect(AppFrame.columnWidthFor(const Size(1180, 820), FormFactor.tablet, FullWindow.always), 1180);
    });
  });

  group('AppFrame', () {
    testWidgets('a phone uses its whole width', (t) async {
      final seen = await pumpFrame(t, const Size(390, 844), screen: 390);
      expect(pageWidth(t), 390);
      expect(seen.size, const Size(390, 844));
      expect(seen.info!.phone, isTrue);
      expect(seen.info!.phoneLandscape, isFalse);
    });

    testWidgets('a phone held sideways keeps the phone column (QA round 5 iPhone L1)', (t) async {
      final seen = await pumpFrame(t, const Size(844, 390), screen: 390);
      expect(pageWidth(t), AppFrame.phoneMaxWidth);
      expect(seen.size, const Size(AppFrame.phoneMaxWidth, 390), reason: 'the page measures its column');
      expect(seen.info!.phoneLandscape, isTrue);
      expect(seen.info!.window, const Size(844, 390));
    });

    testWidgets("a sideways phone's notch only counts where the column reaches it", (t) async {
      final seen = await pumpFrame(t, const Size(844, 390), screen: 390, padding: const EdgeInsets.fromLTRB(47, 0, 47, 21));
      expect(seen.padding, const EdgeInsets.fromLTRB(0, 0, 0, 21));
      AppFrame.fullWindow.request(FullWindow.phoneLandscape);
      await t.pump();
      expect(pageWidth(t), 844);
      expect(MediaQuery.paddingOf(t.element(find.byKey(const ValueKey('page')))), const EdgeInsets.fromLTRB(47, 0, 47, 21));
    });

    testWidgets('a tablet shows the wider column; a short window keeps it (QA round 5 iPad H2, M2)', (t) async {
      final seen = await pumpFrame(t, const Size(1180, 820), screen: 820);
      expect(pageWidth(t), AppFrame.tabletMaxWidth);
      expect(seen.info!.tablet, isTrue);
      await pumpFrame(t, const Size(1180, 540), screen: 820);
      expect(pageWidth(t), AppFrame.tabletMaxWidth, reason: 'Stage Manager: no jump to the full width');
      await pumpFrame(t, const Size(820, 1180), screen: 820);
      expect(pageWidth(t), 820);
    });

    testWidgets('a page asking for the whole window gets it, and gives it back', (t) async {
      await pumpFrame(t, const Size(1180, 820), screen: 820);
      final r = AppFrame.fullWindow.request(FullWindow.always);
      await t.pump();
      expect(pageWidth(t), 1180);
      r.mode = FullWindow.phoneLandscape; // a tablet is no phone
      await t.pump();
      expect(r.mode, FullWindow.phoneLandscape);
      expect(pageWidth(t), AppFrame.tabletMaxWidth);
      r.mode = FullWindow.always;
      await t.pump();
      r.release();
      await t.pump();
      expect(pageWidth(t), AppFrame.tabletMaxWidth);
      r.release(); // twice is harmless
      r.mode = FullWindow.always; // a released request changes nothing
      await t.pump();
      expect(pageWidth(t), AppFrame.tabletMaxWidth);
    });

    testWidgets('the newest request decides; closing it hands back to the one before', (t) async {
      await pumpFrame(t, const Size(844, 390), screen: 390);
      final first = AppFrame.fullWindow.request(FullWindow.phoneLandscape);
      final second = AppFrame.fullWindow.request(FullWindow.never);
      await t.pump();
      expect(AppFrame.fullWindow.mode, FullWindow.never);
      expect(pageWidth(t), AppFrame.phoneMaxWidth);
      second.release();
      await t.pump();
      expect(AppFrame.fullWindow.mode, FullWindow.phoneLandscape);
      expect(pageWidth(t), 844);
      first.mode = FullWindow.phoneLandscape; // unchanged: nothing to do
      first.release();
      await t.pump();
      expect(AppFrame.fullWindow.mode, FullWindow.never);
    });

    testWidgets('a page may ask while it is being built', (t) async {
      FullWindowRequest? r;
      await pumpFrame(
        t,
        const Size(844, 390),
        screen: 390,
        page: Builder(
          builder: (_) {
            r ??= AppFrame.fullWindow.request(FullWindow.phoneLandscape);
            return const SizedBox.expand(key: ValueKey('page'));
          },
        ),
      );
      expect(t.takeException(), isNull);
      expect(pageWidth(t), 844);
      r!.release();
    });

    testWidgets("the native player's fullscreen uses the whole window", (t) async {
      AppOrientation.appControlsOverride = false;
      addTearDown(() => AppOrientation.appControlsOverride = null);
      await pumpFrame(t, const Size(1280, 800), screen: 800);
      expect(pageWidth(t), AppFrame.tabletMaxWidth);
      await AppOrientation.enterVideoFullscreen();
      await t.pump();
      expect(pageWidth(t), 1280);
      await AppOrientation.exitVideoFullscreen();
      await t.pump();
      expect(pageWidth(t), AppFrame.tabletMaxWidth);
    });

    testWidgets('without a frame, pages decide from the window', (t) async {
      t.view.physicalSize = const Size(1024, 768);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      FrameInfo? info;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              info = FrameInfo.of(context);
              return const SizedBox();
            },
          ),
        ),
      );
      expect(info, const FrameInfo(window: Size(1024, 768), formFactor: FormFactor.tablet, columnWidth: 1024));
      expect(info.hashCode, const FrameInfo(window: Size(1024, 768), formFactor: FormFactor.tablet, columnWidth: 1024).hashCode);
    });
  });

  group('sheets and dialogs beside the column (QA round 5 iPad M1)', () {
    Future<GlobalKey<NavigatorState>> pumpTablet(WidgetTester t) async {
      final nav = GlobalKey<NavigatorState>();
      await pumpFrame(t, const Size(1180, 820), screen: 820, navigator: nav);
      return nav;
    }

    Color outsideColor(WidgetTester t) =>
        t.widget<ColoredBox>(find.descendant(of: find.byKey(const ValueKey('frame-outside-column')), matching: find.byType(ColoredBox))).color;

    testWidgets('the dim covers the whole window and a tap beside the column closes the sheet', (t) async {
      final nav = await pumpTablet(t);
      expect(find.byKey(const ValueKey('frame-outside-column')), findsNothing);
      showModalBottomSheet<void>(
        context: nav.currentContext!,
        barrierColor: Colors.black54,
        builder: (_) => const SizedBox(height: 200, child: Text('sheet')),
      );
      await t.pumpAndSettle();
      expect(find.text('sheet'), findsOneWidget);
      expect(outsideColor(t), Colors.black54, reason: 'the same dim as inside the column');
      await t.tapAt(const Offset(40, 400));
      await t.pumpAndSettle();
      expect(find.text('sheet'), findsNothing);
      expect(find.byKey(const ValueKey('frame-outside-column')), findsNothing);
    });

    testWidgets('the dim fades in with the sheet', (t) async {
      final nav = await pumpTablet(t);
      showModalBottomSheet<void>(context: nav.currentContext!, barrierColor: Colors.black54, builder: (_) => const Text('sheet'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      final mid = outsideColor(t).a;
      expect(mid, greaterThan(0));
      expect(mid, lessThan(Colors.black54.a));
      await t.pumpAndSettle();
      expect(outsideColor(t).a, closeTo(Colors.black54.a, 0.001));
    });

    testWidgets('a sheet that must stay open stays open', (t) async {
      final nav = await pumpTablet(t);
      showModalBottomSheet<void>(context: nav.currentContext!, isDismissible: false, builder: (_) => const Text('sheet'));
      await t.pumpAndSettle();
      await t.tapAt(const Offset(40, 400));
      await t.pumpAndSettle();
      expect(find.text('sheet'), findsOneWidget);
    });

    testWidgets('dialogs too; a clear barrier dims nothing but still closes on a tap', (t) async {
      final nav = await pumpTablet(t);
      showGeneralDialog<void>(
        context: nav.currentContext!,
        barrierDismissible: true,
        barrierLabel: 'Close',
        barrierColor: Colors.transparent,
        pageBuilder: (_, _, _) => const Center(child: Text('dialog')),
      );
      await t.pumpAndSettle();
      expect(find.descendant(of: find.byKey(const ValueKey('frame-outside-column')), matching: find.byType(ColoredBox)), findsNothing);
      await t.tapAt(const Offset(1160, 100));
      await t.pumpAndSettle();
      expect(find.text('dialog'), findsNothing);
    });

    testWidgets('only the sheet on top closes', (t) async {
      final nav = await pumpTablet(t);
      showModalBottomSheet<void>(context: nav.currentContext!, builder: (_) => const Text('first'));
      await t.pumpAndSettle();
      showModalBottomSheet<void>(context: nav.currentContext!, builder: (_) => const Text('second'));
      await t.pumpAndSettle();
      await t.tapAt(const Offset(40, 400));
      await t.pumpAndSettle();
      expect(find.text('second'), findsNothing);
      expect(find.text('first'), findsOneWidget);
    });

    testWidgets('a replaced or removed route is forgotten', (t) async {
      final nav = await pumpTablet(t);
      final observer = FrameModalObserver();
      final route = DialogRoute<void>(context: nav.currentContext!, builder: (_) => const Text('dialog'));
      final other = DialogRoute<void>(context: nav.currentContext!, builder: (_) => const Text('other'));
      nav.currentState!.push(route);
      await t.pumpAndSettle();
      observer.didReplace(oldRoute: route, newRoute: other);
      await t.pump();
      expect(AppFrame.modals.top, isNull, reason: 'the replacing route is not active');
      observer.didRemove(other, null);
      nav.currentState!.removeRoute(route);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('frame-outside-column')), findsNothing);
    });

    testWidgets('a full-width page has nothing beside it', (t) async {
      final nav = GlobalKey<NavigatorState>();
      await pumpFrame(t, const Size(390, 844), screen: 390, navigator: nav);
      showModalBottomSheet<void>(context: nav.currentContext!, builder: (_) => const Text('sheet'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('frame-outside-column')), findsNothing);
    });
  });
}
