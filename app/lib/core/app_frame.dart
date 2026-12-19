import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'orientation.dart';
import 'platform/screen_size.dart' as platform;

/// Phone or tablet, told by the screen the app runs on (not by its window: an iPad
/// window in Stage Manager or split view can be as small as a phone's).
enum FormFactor { phone, tablet }

/// When a page wants the whole window instead of the app column.
enum FullWindow {
  /// The page is drawn in the column (every page by default).
  never,

  /// The whole window while a phone is held sideways (the player and Clips: a
  /// 480 px column would leave a sideways phone a strip of video).
  phoneLandscape,

  /// The whole window (the player's fullscreen).
  always,
}

/// What [AppFrame] decided for the current window, for pages that lay themselves
/// out differently on a sideways phone or a tablet.
@immutable
class FrameInfo {
  const FrameInfo({required this.window, required this.formFactor, required this.columnWidth});

  /// The whole window (the page itself may only get [columnWidth] of it).
  final Size window;
  final FormFactor formFactor;

  /// Width of the column the pages are drawn in.
  final double columnWidth;

  bool get phone => formFactor == FormFactor.phone;
  bool get tablet => formFactor == FormFactor.tablet;

  /// A phone held sideways.
  bool get phoneLandscape => phone && window.width > window.height;

  /// The frame's decision, or (no [AppFrame] above, as in most widget tests) one
  /// made from the window alone.
  static FrameInfo of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<_FrameScope>();
    if (scope != null) return scope.info;
    final size = MediaQuery.sizeOf(context);
    return FrameInfo(
      window: size,
      formFactor: AppFrame.formFactorFor(screenShortestSide: null, window: size),
      columnWidth: size.width,
    );
  }

  @override
  bool operator ==(Object other) => other is FrameInfo && other.window == window && other.formFactor == formFactor && other.columnWidth == columnWidth;

  @override
  int get hashCode => Object.hash(window, formFactor, columnWidth);
}

/// Every screen is designed for a phone. The frame draws the app as a centered
/// column: up to [phoneMaxWidth] on a phone (a phone held sideways included, so
/// Home, onboarding or Words keep their layout), up to [tabletMaxWidth] on a tablet
/// or a computer, where Home shows a grid and the player a bigger video. Pages that
/// need the whole window ask for it ([fullWindow]): the player's fullscreen, the
/// player and Clips on a sideways phone.
///
/// Outside the column the frame shows the dim of an open sheet or dialog and closes
/// it on a tap, as a tap on the dim inside the column does ([FrameModalObserver]).
///
/// The widget tree is the same whatever the size, so a rotation or a resized window
/// never rebuilds the pages (or reloads a video).
class AppFrame extends StatelessWidget {
  const AppFrame({super.key, required this.dark, required this.child, this.screenShortestSide});

  final bool dark;
  final Widget child;

  /// The screen's shortest side; read from the platform when null.
  final double? screenShortestSide;

  static const phoneMaxWidth = 480.0;
  static const tabletMaxWidth = 840.0;

  /// Screens at least this wide on their shortest side are tablets (Android's
  /// 600 dp breakpoint; every iPad).
  static const tabletShortestSide = 600.0;

  /// The pages' requests for the whole window.
  static final fullWindow = FullWindowRequests._();

  /// The sheets and dialogs open in the app's navigators.
  static final modals = FrameModals._();

  static FormFactor formFactorFor({required double? screenShortestSide, required Size window}) {
    final side = screenShortestSide ?? window.shortestSide;
    return side >= tabletShortestSide ? FormFactor.tablet : FormFactor.phone;
  }

  /// The column's width in [window].
  static double columnWidthFor(Size window, FormFactor formFactor, FullWindow request) {
    final whole = switch (request) {
      FullWindow.always => true,
      FullWindow.phoneLandscape => formFactor == FormFactor.phone && window.width > window.height,
      FullWindow.never => false,
    };
    if (whole) return window.width;
    return math.min(window.width, formFactor == FormFactor.tablet ? tabletMaxWidth : phoneMaxWidth);
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final formFactor = formFactorFor(screenShortestSide: screenShortestSide ?? platform.screenShortestSide(context), window: mq.size);
    return ListenableBuilder(
      listenable: Listenable.merge([fullWindow, AppOrientation.videoFullscreen]),
      builder: (context, child) {
        final request = AppOrientation.videoFullscreen.value ? FullWindow.always : fullWindow.mode;
        final width = columnWidthFor(mq.size, formFactor, request);
        final info = FrameInfo(window: mq.size, formFactor: formFactor, columnWidth: width);
        return ColoredBox(
          color: dark ? Colors.black : const Color(0xFFE8E8E8),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (width < mq.size.width) const _OutsideColumn(),
              Center(
                child: SizedBox(
                  width: width,
                  // Screens that measure the window see the column they are drawn in.
                  child: MediaQuery(
                    data: _columnMediaQuery(mq, width),
                    child: _FrameScope(info: info, child: child!),
                  ),
                ),
              ),
            ],
          ),
        );
      },
      child: child,
    );
  }

  /// The window's media query, for a column of [width] centered in it: the safe-area
  /// insets on the sides (a sideways iPhone's notch) only count where the column
  /// reaches them.
  static MediaQueryData _columnMediaQuery(MediaQueryData mq, double width) {
    final margin = (mq.size.width - width) / 2;
    EdgeInsets trim(EdgeInsets e) => e.copyWith(left: math.max(0.0, e.left - margin), right: math.max(0.0, e.right - margin));
    return mq.copyWith(size: Size(width, mq.size.height), padding: trim(mq.padding), viewPadding: trim(mq.viewPadding));
  }
}

class _FrameScope extends InheritedWidget {
  const _FrameScope({required this.info, required super.child});
  final FrameInfo info;

  @override
  bool updateShouldNotify(_FrameScope old) => old.info != info;
}

/// Notifies listeners, but never in the middle of building a frame: requests and
/// routes change while the tree is being built (a page's initState, a route removed
/// with its page), when the frame above them can't be rebuilt. Those notifications
/// wait for the frame to finish; any other change is told at once.
class _DeferredNotifier extends ChangeNotifier {
  bool _scheduled = false;

  void _changed() {
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      _settle();
      return;
    }
    if (_scheduled) return;
    _scheduled = true;
    scheduleMicrotask(() {
      if (!_scheduled) return; // told at once since
      _scheduled = false;
      notifyListeners();
    });
  }

  void _settle() {
    _scheduled = false;
    notifyListeners();
  }
}

/// The open requests for the whole window; the newest one decides (a player opened
/// from another player's Up next, then closed, hands the window back to the first).
class FullWindowRequests extends _DeferredNotifier {
  FullWindowRequests._();

  final _open = <FullWindowRequest>[];

  /// What the newest open request asks for.
  FullWindow get mode => _open.isEmpty ? FullWindow.never : _open.last._mode;

  /// Opens a request; [FullWindowRequest.release] it when the page goes away.
  FullWindowRequest request(FullWindow mode) {
    final r = FullWindowRequest._(this, mode);
    _open.add(r);
    _changed();
    return r;
  }

  @visibleForTesting
  void reset() {
    _open.clear();
    _changed();
  }
}

/// One page's request for the whole window.
class FullWindowRequest {
  FullWindowRequest._(this._owner, this._mode);

  final FullWindowRequests _owner;
  FullWindow _mode;

  FullWindow get mode => _mode;
  set mode(FullWindow value) {
    if (value == _mode) return;
    _mode = value;
    if (_owner._open.contains(this)) _owner._changed();
  }

  void release() {
    if (_owner._open.remove(this)) _owner._changed();
  }
}

/// The sheets and dialogs (popup routes) open in the app's navigators, newest last.
class FrameModals extends _DeferredNotifier {
  FrameModals._();

  final _open = <PopupRoute<dynamic>>[];

  /// The sheet or dialog on top, if one is open.
  PopupRoute<dynamic>? get top {
    for (final r in _open.reversed) {
      if (r.isActive) return r;
    }
    return null;
  }

  void _add(PopupRoute<dynamic> route) {
    _open.add(route);
    _changed();
  }

  void _remove(Route<dynamic> route) {
    if (_open.remove(route)) _changed();
  }

  @visibleForTesting
  void reset() {
    _open.clear();
    _changed();
  }
}

/// Tells [AppFrame] about the sheets and dialogs of a navigator. Install one per
/// navigator (the router's root navigator and each shell branch).
class FrameModalObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PopupRoute) AppFrame.modals._add(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => AppFrame.modals._remove(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => AppFrame.modals._remove(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) AppFrame.modals._remove(oldRoute);
    if (newRoute is PopupRoute) AppFrame.modals._add(newRoute);
  }
}

/// The window outside the column: dimmed like the column while a sheet or dialog
/// is open, and a tap there closes it, as a tap on the dim inside the column does.
class _OutsideColumn extends StatelessWidget {
  const _OutsideColumn();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppFrame.modals,
      builder: (context, _) {
        final route = AppFrame.modals.top;
        final color = route?.barrierColor;
        if (route == null) return const SizedBox.shrink();
        return ExcludeSemantics(
          child: GestureDetector(
            key: const ValueKey('frame-outside-column'),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (route.barrierDismissible && route.isCurrent) route.navigator?.maybePop();
            },
            child: color == null || color.a == 0
                ? const SizedBox.expand()
                : AnimatedBuilder(
                    animation: route.animation ?? kAlwaysCompleteAnimation,
                    builder: (context, _) {
                      final t = route.barrierCurve.transform((route.animation?.value ?? 1).clamp(0.0, 1.0));
                      return ColoredBox(
                        color: color.withValues(alpha: color.a * t),
                        child: const SizedBox.expand(),
                      );
                    },
                  ),
          ),
        );
      },
    );
  }
}
