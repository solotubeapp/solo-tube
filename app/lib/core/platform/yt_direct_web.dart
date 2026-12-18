import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// Calls `player.<method>(args...)` on the YouTube IFrame API player whose
/// controller key is [key] (the player screen keys its controller by video id)
/// directly. Returns false if the player isn't there (yet), so the caller can fall
/// back to the plugin's bridge.
///
/// Why: on web, youtube_player_iframe (6.0.4) posts each call as a string that the
/// player page parses with `JSON.parse(args)`, so only one argument gets through:
/// `player.seekTo(12.5, true)` throws and nothing happens, and any other script
/// (such as unloading YouTube's caption module) is refused. The player page lives in
/// a same-origin srcdoc iframe, so its `player` object can be called directly.
bool ytDirectCall(String key, String method, List<Object> args) {
  final id = _elementId(key);
  try {
    final frames = web.document.querySelectorAll('iframe');
    for (var i = 0; i < frames.length; i++) {
      final frame = frames.item(i);
      if (frame == null || !frame.isA<web.HTMLIFrameElement>()) continue;
      final f = frame as web.HTMLIFrameElement;
      final doc = f.contentDocument;
      if (doc == null || doc.getElementById(id) == null) continue;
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

/// The id of the player's element in its frame: youtube_player_iframe names it
/// `youtube_<key>` with every '-' turned into '_' (video ids often contain '-').
String _elementId(String key) => 'youtube_${key.replaceAll('-', '_')}';

JSAny? _js(Object a) => switch (a) {
  final num n => n.toJS,
  final bool b => b.toJS,
  final String s => s.toJS,
  _ => a.jsify(),
};

/// Makes the YouTube iframe of the player keyed [key] ignore every touch and mouse event, so
/// YouTube never shows its own title bar, "More videos" row or logo in response to a
/// tap or hover (on iPhone Safari a tap otherwise reaches the iframe even under
/// Flutter's overlay). All input is handled by the app's own player overlay.
void ytLockInput(String key) {
  final id = _elementId(key);
  try {
    final frames = web.document.querySelectorAll('iframe');
    for (var i = 0; i < frames.length; i++) {
      final frame = frames.item(i);
      if (frame == null || !frame.isA<web.HTMLIFrameElement>()) continue;
      final f = frame as web.HTMLIFrameElement;
      final doc = f.contentDocument;
      if (doc == null) continue;
      final inner = doc.getElementById(id);
      if (inner == null) continue;
      f.style.pointerEvents = 'none';
      if (inner.isA<web.HTMLElement>()) (inner as web.HTMLElement).style.pointerEvents = 'none';
      final kids = doc.querySelectorAll('iframe');
      for (var j = 0; j < kids.length; j++) {
        final k = kids.item(j);
        if (k != null && k.isA<web.HTMLElement>()) (k as web.HTMLElement).style.pointerEvents = 'none';
      }
      final body = doc.body;
      if (body != null) body.style.pointerEvents = 'none';
    }
  } catch (_) {}
}
