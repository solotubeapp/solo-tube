import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/widgets/config_error_app.dart';
import 'package:solo_tube/widgets/logo.dart';

import '../support/harness.dart' show loadFonts;

/// A release build missing its configuration stops with a readable message.
void main() {
  testWidgets('shows the logo, a title and the message, without overflow on a small phone', (tester) async {
    await tester.runAsync(loadFonts);
    tester.view.physicalSize = const Size(320, 568) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const ConfigErrorApp(message: 'Firebase is not configured for this build.'));
    expect(find.byType(AppLogo), findsOneWidget);
    expect(find.text('Solo Tube can’t start'), findsOneWidget);
    expect(find.text('Firebase is not configured for this build.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
