import 'package:web/web.dart' as web;

import 'legacy_hash.dart';

/// The address the web app is served from: the document's `<base href>` resolved
/// against the page. Relative data and audio URLs resolve against it, never against
/// the page address, which is a deep route such as /channel/xyz with path URLs.
Uri? appBaseUri() => Uri.tryParse(web.document.baseURI);

/// Links shared before the switch to path URLs look like `/#/watch/abc?t=12`.
/// Rewrites such an address in place (no reload, no extra history entry) to
/// `/watch/abc?t=12` before the router reads it.
void redirectLegacyHashUrl() {
  final hash = web.window.location.hash;
  final base = appBaseUri();
  if (base == null) return;
  final target = legacyHashTarget(hash, base);
  if (target != null) web.window.history.replaceState(null, '', target.toString());
}
