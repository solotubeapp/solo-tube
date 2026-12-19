import 'dart:async';
import 'dart:typed_data';

import 'browser_host.dart';
import 'web_share.dart';

/// Shares a file through the Web Share API where the browser can share files
/// (iPhone Safari, Android Chrome). False off the web and where the browser can't,
/// so the caller falls back; a share the learner cancels counts as handled.
Future<bool> webShareFile({required Uint8List bytes, required String name, required String mime, required String title, required String text}) async {
  final host = BrowserHost.instance;
  if (host == null) return false;
  try {
    if (!host.navigatorHas('canShare')) return false;
    final file = BrowserFile(bytes: bytes, name: name, mime: mime);
    if (!host.canShareFile(file, title: title, text: text)) return false;
    await host.share(title: title, text: text, file: file);
    return true;
  } catch (e) {
    return isShareAbort(e);
  }
}

/// How long a download's object URL is kept before it is released.
const downloadUrlLife = Duration(minutes: 1);

/// Saves a file through a download link. False off the web and if the browser refused.
bool webDownload(Uint8List bytes, {required String name, required String mime}) {
  final host = BrowserHost.instance;
  if (host == null) return false;
  try {
    final url = host.createObjectUrl(bytes, mime);
    host.clickDownload(url, name);
    Timer(downloadUrlLife, () => host.revokeObjectUrl(url));
    return true;
  } catch (_) {
    return false;
  }
}
