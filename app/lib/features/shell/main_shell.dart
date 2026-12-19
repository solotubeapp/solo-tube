import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_frame.dart';
import '../../core/words.dart';
import '../../theme/app_theme.dart';
import '../../theme/colors.dart';
import '../../core/platform/app_platform.dart';

class MainShell extends ConsumerStatefulWidget {
  const MainShell({super.key, required this.shell});
  final StatefulNavigationShell shell;

  @override
  ConsumerState<MainShell> createState() => _MainShellState();
}

class _MainShellState extends ConsumerState<MainShell> {
  // Clips on a phone held sideways takes the whole screen: the video beside its
  // lines and controls (QA round 5 M2). The other tabs keep the app column.
  late final FullWindowRequest _window;

  @override
  void initState() {
    super.initState();
    _window = AppFrame.fullWindow.request(_modeFor(widget.shell));
  }

  static FullWindow _modeFor(StatefulNavigationShell shell) => shell.currentIndex == 1 ? FullWindow.phoneLandscape : FullWindow.never;

  @override
  void didUpdateWidget(MainShell old) {
    super.didUpdateWidget(old);
    _window.mode = _modeFor(widget.shell);
  }

  @override
  void dispose() {
    _window.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shell = widget.shell;
    // Clips is always dark, and so is the tab bar under it.
    final p = shell.currentIndex == 1 ? buildTheme(Brightness.dark) : Theme.of(context);
    final pal = p.extension<StPalette>() ?? StPalette.dark;
    final due = ref.watch(dueWordsCountProvider); // wave 2: Words tab badge
    final muted = pal.muted;
    final fg = pal.text;
    Widget item(int i, IconData icon, IconData active, String label, {int badge = 0}) {
      final on = shell.currentIndex == i;
      return Expanded(
        child: Semantics(
          selected: on,
          button: true,
          label: badge > 0 ? '$label, $badge ${badge == 1 ? 'word' : 'words'} due' : label,
          excludeSemantics: true,
          child: InkResponse(
            onTap: () {
              HapticFeedback.selectionClick();
              shell.goBranch(i, initialLocation: i == shell.currentIndex);
            },
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Icon(on ? active : icon, size: 24, color: on ? fg : muted),
                    if (badge > 0)
                      Positioned(
                        top: -5,
                        right: -12,
                        child: Container(
                          constraints: const BoxConstraints(minWidth: 20),
                          height: 17,
                          padding: const EdgeInsets.symmetric(horizontal: 5),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: StColors.green,
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(color: p.scaffoldBackgroundColor, width: 2),
                          ),
                          child: Text(
                            badge > 99 ? '99+' : '$badge',
                            style: const TextStyle(fontSize: 10, height: 1, fontWeight: FontWeight.w800, color: StColors.greenInk),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  label,
                  style: TextStyle(fontSize: 12, fontWeight: on ? FontWeight.w700 : FontWeight.w600, color: on ? fg : muted),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      body: shell,
      bottomNavigationBar: ColoredBox(
        color: p.scaffoldBackgroundColor,
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 60,
            child: Row(
              children: [
                item(0, Icons.home_outlined, Icons.home_rounded, 'Home'),
                item(1, Icons.smart_display_outlined, Icons.smart_display_rounded, 'Clips'),
                item(2, Icons.style_outlined, Icons.style_rounded, 'Words', badge: due),
                item(3, Icons.person_outline_rounded, Icons.person_rounded, 'Profile'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// System Back (Android) on the Clips, Words or Profile tab goes to Home first; only Back
/// on Home leaves the app (tabs keep no back stack: goBranch). canPop is known ahead of
/// time, so Android 13+ predictive back previews the right result: the back-to-home
/// animation on Home, staying in the app elsewhere. Pages pushed inside a tab are popped
/// by their own navigator before this is asked. The web keeps the browser's history
/// (it already walks back through the tabs).
class TabBackToHome extends StatelessWidget {
  const TabBackToHome({super.key, required this.shell, required this.child});
  final StatefulNavigationShell shell;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: AppPlatform.isWeb || shell.currentIndex == 0,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) shell.goBranch(0);
    },
    child: child,
  );
}
