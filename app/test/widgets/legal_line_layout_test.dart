import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/core/site_links.dart';
import 'package:solo_tube/widgets/legal_line.dart';

import '../support/harness.dart' show loadFonts;

RenderBox _areas(WidgetTester t) => t.renderObject<RenderBox>(find.byWidgetPredicate((w) => w.runtimeType.toString() == '_LinkAreas'));

Widget _host({String prefix = 'By continuing you agree to our', double scale = 1, TargetPlatform platform = TargetPlatform.iOS}) => MaterialApp(
  theme: buildTheme(Brightness.dark),
  home: MediaQuery(
    data: MediaQueryData(size: const Size(390, 844), textScaler: TextScaler.linear(scale)),
    child: Scaffold(
      body: Center(
        child: Builder(
          builder: (c) => Theme(
            data: Theme.of(c).copyWith(platform: platform),
            child: SizedBox(width: 300, child: LegalConsentLine(prefix: prefix)),
          ),
        ),
      ),
    ),
  ),
);

void main() {
  setUpAll(loadFonts);

  testWidgets('intrinsic sizes and the dry layout follow the sentence plus the room for the targets', (t) async {
    await t.pumpWidget(_host());
    final box = _areas(t);
    final para = t.renderObject<RenderParagraph>(find.byKey(const ValueKey('legal-text')));
    final room = (box.size.height - para.size.height) / 2;
    expect(room, greaterThan(0), reason: 'a 44 px target is taller than a 12 px line');
    expect(box.getMinIntrinsicWidth(double.infinity), para.getMinIntrinsicWidth(double.infinity));
    expect(box.getMaxIntrinsicWidth(double.infinity), para.getMaxIntrinsicWidth(double.infinity));
    expect(box.getMinIntrinsicHeight(300), closeTo(para.getMinIntrinsicHeight(300) + 2 * room, 0.01));
    final dry = box.getDryLayout(const BoxConstraints(maxWidth: 300));
    expect(dry, box.size);
    final narrow = box.getDryLayout(const BoxConstraints(maxWidth: 120));
    expect(narrow.height, greaterThan(dry.height), reason: 'wraps onto more lines');
  });

  testWidgets('a new prefix, text size or platform moves and resizes the targets', (t) async {
    await t.pumpWidget(_host());
    Rect target() => t.getRect(find.byKey(const ValueKey('legal-${SitePages.terms}')));
    final before = target();
    final height = _areas(t).size.height;

    await t.pumpWidget(_host(prefix: 'Signing in means you accept our'));
    expect(target(), isNot(before), reason: 'the ranges moved with the words');

    await t.pumpWidget(_host(prefix: 'Signing in means you accept our', platform: TargetPlatform.android));
    expect(target().height, greaterThanOrEqualTo(48), reason: 'Android targets are 48');
    final androidHeight = _areas(t).size.height;
    expect(androidHeight, greaterThan(height));

    await t.pumpWidget(_host(prefix: 'Signing in means you accept our', platform: TargetPlatform.android, scale: 2));
    expect(_areas(t).size.height, isNot(androidHeight), reason: 'bigger text needs less room');
    expect(target().height, greaterThanOrEqualTo(48));

    // Same values again: nothing to lay out.
    await t.pumpWidget(_host(prefix: 'Signing in means you accept our', platform: TargetPlatform.android, scale: 2));
    expect(_areas(t).debugNeedsLayout, isFalse);
  });
}
