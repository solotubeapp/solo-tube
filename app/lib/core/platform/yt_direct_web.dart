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
  final p = _player(key);
  if (p == null || !p.has(method)) return false; // API not ready yet
  try {
    p.callMethodVarArgs<JSAny?>(method.toJS, [for (final a in args) _js(a)]);
    return true;
  } catch (_) {
    return false;
  }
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

/// Reads the state of the player keyed [key] straight from the IFrame API, for the
/// ad detector: `getPlayerState()`, `getCurrentTime()`, `getDuration()` and
/// `getVideoData().video_id`. Null if the player isn't ready.
({int state, double time, double duration, String videoId})? ytDirectRead(String key) {
  final p = _player(key);
  if (p == null) return null;
  try {
    double n(String m, double unknown) {
      final v = p.has(m) ? p.callMethod<JSAny?>(m.toJS) : null;
      return v != null && v.isA<JSNumber>() ? (v as JSNumber).toDartDouble : unknown;
    }

    var id = '';
    if (p.has('getVideoData')) {
      final data = p.callMethod<JSAny?>('getVideoData'.toJS);
      if (data != null && data.isA<JSObject>()) {
        final v = (data as JSObject)['video_id'];
        if (v != null && v.isA<JSString>()) id = (v as JSString).toDart;
      }
    }
    return (
      state: n('getPlayerState', -2).toInt(), // -2: PlayerState.unknown
      time: n('getCurrentTime', 0),
      duration: n('getDuration', 0),
      videoId: id,
    );
  } catch (_) {
    return null;
  }
}

/// The IFrame API player object of the player keyed [key], or null.
JSObject? _player(String key) {
  final id = _elementId(key);
  try {
    final frames = web.document.querySelectorAll('iframe');
    for (var i = 0; i < frames.length; i++) {
      final frame = frames.item(i);
      if (frame == null || !frame.isA<web.HTMLIFrameElement>()) continue;
      final f = frame as web.HTMLIFrameElement;
      final doc = f.contentDocument;
      if (doc == null || doc.getElementById(id) == null) continue;
      final player = (f.contentWindow as JSObject?)?['player'];
      if (player == null || player.isUndefinedOrNull || !player.isA<JSObject>()) return null;
      return player as JSObject;
    }
  } catch (_) {}
  return null;
}

/// Makes the YouTube iframe of the player keyed [key] ignore every touch and mouse event, so
/// YouTube never shows its own title bar, "More videos" row or logo in response to a
/// tap or hover (on iPhone Safari a tap otherwise reaches the iframe even under
/// Flutter's overlay). All input is handled by the app's own player overlay.
void ytLockInput(String key) => ytSetInputLocked(key, true);

/// Locks ([locked] true, see [ytLockInput]) or unlocks the YouTube iframe's input.
/// Unlocked only while an ad plays, so its Skip button can be tapped.
void ytSetInputLocked(String key, bool locked) {
  final id = _elementId(key);
  final value = locked ? 'none' : 'auto';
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
      f.style.pointerEvents = value;
      if (inner.isA<web.HTMLElement>()) (inner as web.HTMLElement).style.pointerEvents = value;
      final kids = doc.querySelectorAll('iframe');
      for (var j = 0; j < kids.length; j++) {
        final k = kids.item(j);
        if (k != null && k.isA<web.HTMLElement>()) (k as web.HTMLElement).style.pointerEvents = value;
      }
      final body = doc.body;
      if (body != null) body.style.pointerEvents = value;
      // The plugin's page sets pointer-events on <html> (PlayerParams.pointerEvents)
      // and the rest inherits it.
      final root = doc.documentElement;
      if (root != null && root.isA<web.HTMLElement>()) (root as web.HTMLElement).style.pointerEvents = value;
    }
  } catch (_) {}
}

/// Turns the player page's crop on (YouTube's UI hidden outside the visible area)
/// or off (during an ad, so its Skip button can be reached) for the player keyed
/// [key]. See assets/player/player.html.
void ytSetCrop(String key, bool on) {
  final id = _elementId(key);
  try {
    final frames = web.document.querySelectorAll('iframe');
    for (var i = 0; i < frames.length; i++) {
      final frame = frames.item(i);
      if (frame == null || !frame.isA<web.HTMLIFrameElement>()) continue;
      final f = frame as web.HTMLIFrameElement;
      final doc = f.contentDocument;
      if (doc == null || doc.getElementById(id) == null) continue;
      final root = doc.documentElement;
      if (root == null) continue;
      if (on) {
        root.classList.remove('st-uncrop');
      } else {
        root.classList.add('st-uncrop');
      }
    }
  } catch (_) {}
}
