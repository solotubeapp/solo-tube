import 'package:material_ui/material_ui.dart';

import '../core/site_links.dart';
import '../theme/colors.dart';
import 'tap_target.dart';

/// "By continuing you agree to our Terms and Privacy Policy.", with both names
/// opening the page on the public site.
///
/// The two names are inline widgets, each its own link for VoiceOver / TalkBack
/// (QA round 4 #13: as tappable text spans they were missing from the web's
/// accessibility tree), reading the same as plain text spans. Each answers touches
/// over a full-size target (QA round 6: they were 38x19 and 85x19): the line with
/// the links grows to that height, the words keep their baseline.
class LegalConsentLine extends StatelessWidget {
  const LegalConsentLine({super.key, this.prefix = 'By continuing you agree to our'});
  final String prefix;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final base = TextStyle(fontSize: 12, height: 1.6, color: p.muted);
    final link = base.copyWith(color: p.text2, fontWeight: FontWeight.w600, decoration: TextDecoration.underline, decorationColor: p.muted);
    InlineSpan linkSpan(String text, String page) => WidgetSpan(
      alignment: PlaceholderAlignment.baseline,
      baseline: TextBaseline.alphabetic,
      child: Semantics(
        container: true,
        link: true,
        label: text,
        hint: 'Opens in the browser',
        onTap: () => openSite(page),
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => openSite(page),
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: minTapTarget(context), minHeight: minTapTarget(context)),
              child: Center(widthFactor: 1, heightFactor: 1, child: Text(text, style: link)),
            ),
          ),
        ),
      ),
    );
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: '$prefix '),
          linkSpan('Terms', SitePages.terms),
          const TextSpan(text: ' and '),
          linkSpan('Privacy Policy', SitePages.privacy),
          const TextSpan(text: '.'),
        ],
      ),
      textAlign: TextAlign.center,
      style: base,
    );
  }
}
