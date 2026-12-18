import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// Opens the system share sheet through the Web Share API. Returns false where the
/// API is missing (desktop Firefox...) so the caller can copy the link instead; a
/// share the learner cancels counts as handled.
Future<bool> webShare({required String title, required String text, required String url}) async {
  try {
    final nav = web.window.navigator;
    if (!(nav as JSObject).has('share')) return false;
    await nav.share(web.ShareData(title: title, text: text, url: url)).toDart;
    return true;
  } catch (e) {
    // AbortError: the learner closed the sheet. Anything else: fall back to copying.
    return e.toString().contains('AbortError');
  }
}

/// The page's own address.
Uri? pageUri() => Uri.base;
