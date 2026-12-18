import 'package:flutter_test/flutter_test.dart';

import '../support/harness.dart';

/// Every page header sits at the same inset under the status bar (QA: some were
/// flush at the top, others 10 px down, which jumped when moving between them).
void main() {
  final now = DateTime(2026, 12, 18, 9);

  for (final (location, tooltip) in [
    ('/settings', 'Back'),
    ('/settings/devices', 'Back'),
    ('/stats', 'Back'),
    ('/streak', 'Back'),
    ('/invite', 'Back'),
    ('/flashcards', 'Back to My words'),
  ]) {
    testWidgets('$location: the back button sits 10 px under the safe area like every header', (tester) async {
      await pumpApp(tester, location: location, now: now);
      await tester.pumpAndSettle();
      final back = tester.getRect(find.byTooltip(tooltip).first);
      expect(back.center.dy, closeTo(34, 2), reason: '$location header inset');
    });
  }

  for (final location in ['/premium', '/devices/limit']) {
    testWidgets('$location: Close sits where the Premium screen puts it', (tester) async {
      await pumpApp(tester, location: location, now: now);
      await tester.pumpAndSettle();
      final close = tester.getRect(find.byTooltip('Close').first);
      expect(close.top, 8, reason: '4 px inset + the 48 px tap target around a 40 px button');
      expect(close.right, closeTo(390 - 12, 0.5));
    });
  }
}
