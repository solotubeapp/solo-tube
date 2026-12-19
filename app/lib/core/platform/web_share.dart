import 'browser_host.dart';

/// Opens the system share sheet through the Web Share API (iPhone Safari, Android
/// Chrome). Returns false off the web and where the API is missing (desktop
/// Firefox...), so the caller can copy the link instead; a share the learner
/// cancels counts as handled.
Future<bool> webShare({required String title, required String text, required String url}) async {
  final host = BrowserHost.instance;
  if (host == null) return false;
  try {
    if (!host.navigatorHas('share')) return false;
    await host.share(title: title, text: text, url: url.isEmpty ? null : url);
    return true;
  } catch (e) {
    return isShareAbort(e);
  }
}

/// Whether [error] from `navigator.share` is the learner closing the sheet
/// (AbortError), not a failure to fall back from.
bool isShareAbort(Object error) => error.toString().contains('AbortError');
