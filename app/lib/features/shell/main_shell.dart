import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

class MainShell extends StatelessWidget {
  const MainShell({super.key, required this.shell});
  final StatefulNavigationShell shell;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context);
    final muted = p.brightness == Brightness.dark ? const Color(0xFFB0B0B0) : const Color(0xFF616161);
    final fg = p.brightness == Brightness.dark ? const Color(0xFFFAFAFA) : const Color(0xFF212121);
    Widget item(int i, IconData icon, IconData active, String label) {
      final on = shell.currentIndex == i;
      return Expanded(
        child: Semantics(
          selected: on,
          button: true,
          label: label,
          excludeSemantics: true,
          child: InkResponse(
            onTap: () {
              HapticFeedback.selectionClick();
              shell.goBranch(i, initialLocation: i == shell.currentIndex);
            },
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(on ? active : icon, size: 24, color: on ? fg : muted),
                const SizedBox(height: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: on ? FontWeight.w700 : FontWeight.w600,
                    color: on ? fg : muted,
                  ),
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
                item(2, Icons.style_outlined, Icons.style_rounded, 'Words'),
                item(3, Icons.person_outline_rounded, Icons.person_rounded, 'Profile'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
