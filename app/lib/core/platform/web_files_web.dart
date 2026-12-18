import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Shares a file through the Web Share API where the browser can share files
/// (iPhone Safari, Android Chrome). False where it can't, so the caller falls back
/// to copying the link; a share the learner cancels counts as handled.
Future<bool> webShareFile({required Uint8List bytes, required String name, required String mime, required String title, required String text}) async {
  try {
    final nav = web.window.navigator;
    if (!(nav as JSObject).has('canShare')) return false;
    final file = web.File([bytes.toJS].toJS, name, web.FilePropertyBag(type: mime));
    final data = web.ShareData(files: [file].toJS, title: title, text: text);
    if (!nav.canShare(data)) return false;
    await nav.share(data).toDart;
    return true;
  } catch (e) {
    return e.toString().contains('AbortError');
  }
}

/// Saves a file through a download link. False if the browser refused.
bool webDownload(Uint8List bytes, {required String name, required String mime}) {
  try {
    final blob = web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: mime));
    final url = web.URL.createObjectURL(blob);
    final a = web.HTMLAnchorElement()
      ..href = url
      ..download = name
      ..style.display = 'none';
    web.document.body?.append(a);
    a.click();
    a.remove();
    Timer(const Duration(minutes: 1), () => web.URL.revokeObjectURL(url));
    return true;
  } catch (_) {
    return false;
  }
}
