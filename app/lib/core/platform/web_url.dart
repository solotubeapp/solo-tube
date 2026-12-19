import 'browser_host.dart';
import 'legacy_hash.dart';

/// The address the web app is served from: the document's `<base href>` resolved
/// against the page; null off the web. Relative data and audio URLs resolve against
/// it, never against the page address, which is a deep route such as /channel/xyz
/// with path URLs.
Uri? appBaseUri() {
  final host = BrowserHost.instance;
  return host == null ? null : Uri.tryParse(host.baseUri);
}

/// Links shared before the switch to path URLs look like `/#/watch/abc?t=12`.
/// Rewrites such an address in place (no reload, no extra history entry) to
/// `/watch/abc?t=12` before the router reads it. Nothing to do off the web.
void redirectLegacyHashUrl() {
  final host = BrowserHost.instance;
  final base = appBaseUri();
  if (host == null || base == null) return;
  final target = legacyHashTarget(host.locationHash, base);
  if (target != null) host.replaceUrl(target.toString());
}
