import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// Calls `player.<method>(args...)` on the YouTube IFrame API player of [videoId]
/// directly. Returns false if the player isn't there (yet), so the caller can fall
/// back to the plugin's bridge.
///
/// Why: on web, youtube_player_iframe (6.0.4) posts each call as a string that the
/// player page parses with `JSON.parse(args)`, so only one argument gets through:
/// `player.seekTo(12.5, true)` throws and nothing happens, and any other script
/// (such as unloading YouTube's caption module) is refused. The player page lives in
/// a same-origin srcdoc iframe, so its `player` object can be called directly.
bool ytDirectCall(String videoId, String method, List<Object> args) {
  try {
    final frames = web.document.querySelectorAll('iframe');
    for (var i = 0; i < frames.length; i++) {
      final frame = frames.item(i);
      if (frame == null || !frame.isA<web.HTMLIFrameElement>()) continue;
      final f = frame as web.HTMLIFrameElement;
      final doc = f.contentDocument;
      if (doc == null || doc.getElementById('youtube_$videoId') == null) continue;
      final win = f.contentWindow;
      if (win == null) return false;
      final player = (win as JSObject)['player'];
      if (player == null || player.isUndefinedOrNull || !player.isA<JSObject>()) return false;
      final p = player as JSObject;
      if (!p.has(method)) return false; // API not ready yet
      p.callMethodVarArgs<JSAny?>(method.toJS, [for (final a in args) _js(a)]);
      return true;
    }
  } catch (_) {}
  return false;
}

JSAny? _js(Object a) => switch (a) {
  final num n => n.toJS,
  final bool b => b.toJS,
  final String s => s.toJS,
  _ => a.jsify(),
};
