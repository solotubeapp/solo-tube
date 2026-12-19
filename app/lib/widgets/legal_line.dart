import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../core/site_links.dart';
import '../theme/colors.dart';

/// "By continuing you agree to our Terms and Privacy Policy.", with both names
/// opening the page on the public site.
class LegalConsentLine extends StatefulWidget {
  const LegalConsentLine({super.key, this.prefix = 'By continuing you agree to our'});
  final String prefix;

  @override
  State<LegalConsentLine> createState() => _LegalConsentLineState();
}

class _LegalConsentLineState extends State<LegalConsentLine> {
  late final _terms = TapGestureRecognizer()..onTap = () => openSite(SitePages.terms);
  late final _privacy = TapGestureRecognizer()..onTap = () => openSite(SitePages.privacy);

  @override
  void dispose() {
    _terms.dispose();
    _privacy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final link = TextStyle(color: p.text2, fontWeight: FontWeight.w600, decoration: TextDecoration.underline, decorationColor: p.muted);
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: '${widget.prefix} '),
          TextSpan(text: 'Terms', style: link, recognizer: _terms, mouseCursor: SystemMouseCursors.click),
          const TextSpan(text: ' and '),
          TextSpan(text: 'Privacy Policy', style: link, recognizer: _privacy, mouseCursor: SystemMouseCursors.click),
          const TextSpan(text: '.'),
        ],
      ),
      textAlign: TextAlign.center,
      style: TextStyle(fontSize: 12, height: 1.6, color: p.muted),
    );
  }
}
