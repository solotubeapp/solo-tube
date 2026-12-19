import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/core/platform/back_trap.dart';
import 'package:solo_tube/core/platform/browser_history.dart';

/// A browser history: a stack of entries and the popstate listener.
class _History implements BrowserHistory {
  int entries = 1;
  int index = 0;
  bool Function()? listener;
  final routerSaw = <int>[]; // pops the rest of the page (the router) received

  @override
  void pushDuplicate() {
    entries = index + 2;
    index++;
  }

  /// Real browsers move back asynchronously; when set, [back] waits for [land].
  bool asyncBack = false;
  int _pendingBacks = 0;

  @override
  void back() => asyncBack ? _pendingBacks++ : pressBack();

  void land() {
    for (; _pendingBacks > 0; _pendingBacks--) {
      pressBack();
    }
  }

  /// The learner presses the browser's Back.
  void pressBack() {
    if (index == 0) return;
    index--;
    final handled = listener?.call() ?? false;
    if (!handled) routerSaw.add(index);
  }

  @override
  void listen(bool Function() onPop) => listener = onPop;

  @override
  void unlisten() => listener = null;

  @override
  String location = '/home';
}

void main() {
  late _History h;
  late BackTrap trap;
  var exits = 0;

  setUp(() {
    h = _History();
    trap = BackTrap(h);
    exits = 0;
  });

  test('Back while armed leaves the mode, not the page', () {
    trap.arm(() => exits++);
    expect(h.index, 1, reason: 'an extra entry for the same address');
    h.pressBack();
    expect(exits, 1);
    expect(h.routerSaw, isEmpty, reason: 'the router never sees the Back that left fullscreen');
    expect(trap.armed, isFalse);

    trap.release(); // the screen reacts to fullscreen ending: nothing left to drop
    expect(h.index, 0);
    h.pressBack();
    expect(h.routerSaw, isEmpty, reason: 'nothing before the first entry');
  });

  test('leaving with the Exit button drops the extra entry, so the next Back leaves the page', () {
    h
      ..entries = 2
      ..index = 1; // came from Home
    trap.arm(() => exits++);
    expect(h.index, 2);
    trap.release();
    expect(h.index, 1);
    expect(exits, 0);
    expect(h.routerSaw, isEmpty, reason: 'our own Back is swallowed');
    h.pressBack();
    expect(h.routerSaw, [0], reason: 'a normal Back now reaches the router');
  });

  test('entering fullscreen again works after leaving it', () {
    trap.arm(() => exits++);
    trap.release();
    trap.arm(() => exits++);
    expect(h.index, 1);
    h.pressBack();
    expect(exits, 1);
  });

  test('fullscreen entered again before the browser finished going back', () {
    h.asyncBack = true;
    trap.arm(() => exits++);
    trap.release();
    trap.arm(() => exits++); // the Back from release hasn't landed yet
    h.land();
    expect(h.index, 1, reason: 'armed again once our own Back landed');
    expect(trap.armed, isTrue);
    h.pressBack();
    expect(exits, 1);
    expect(h.routerSaw, isEmpty);
  });

  test('disposed: Back goes to the router again', () {
    h
      ..entries = 2
      ..index = 1;
    trap.arm(() => exits++);
    trap.dispose();
    h.pressBack();
    expect(exits, 0);
    expect(h.routerSaw, [1]);
  });

  test('no browser history (native apps): a no-op', () {
    final native = BackTrap();
    native.arm(() => exits++);
    expect(native.armed, isFalse);
    native.release();
    native.dispose();
  });
}
