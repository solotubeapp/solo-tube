import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import 'config.dart';

/// Pages of the public site the app links to (Terms, Privacy, Support), on
/// [AppConfig.siteBase] so they follow the domain once it is live.
abstract final class SitePages {
  static const terms = '/terms';
  static const privacy = '/privacy';
  static const support = '/support';

  static Uri uri(String path) => Uri.parse('${AppConfig.siteBase}$path');
}

/// Opens a URL outside the app; replaced in tests.
@visibleForTesting
Future<bool> Function(Uri uri) externalUrlOpener = (uri) => launchUrl(uri, mode: LaunchMode.externalApplication);

/// Opens [uri] outside the app (the browser, a store). Never throws.
Future<void> openExternal(Uri uri) async {
  try {
    await externalUrlOpener(uri);
  } catch (_) {}
}

/// Opens a page of the public site ([SitePages]) in the browser. Never throws.
Future<void> openSite(String path) => openExternal(SitePages.uri(path));

/// The app's version as shown in Settings, e.g. "0.1.0 (1)". Release builds pass
/// the store version with `--dart-define=APP_VERSION=1.2.0+34`; the default is
/// kept equal to pubspec.yaml's version (a test checks it).
const appVersionRaw = String.fromEnvironment('APP_VERSION', defaultValue: '0.1.0+1');

String get appVersionLabel {
  final parts = appVersionRaw.split('+');
  return parts.length == 2 ? '${parts[0]} (${parts[1]})' : appVersionRaw;
}
