// Direct calls into the web YouTube player: false / null / nothing off the web.
//
// Why: on web, youtube_player_iframe (6.0.4) posts each call as a string that the
// player page parses with `JSON.parse(args)`, so only one argument gets through:
// `player.seekTo(12.5, true)` throws and nothing happens, and any other script
// (such as unloading YouTube's caption module) is refused. The player page lives in
// a same-origin srcdoc iframe, so its `player` object can be called directly.
import 'browser_host.dart';

/// The id of the player's element in its frame: youtube_player_iframe names it
/// `youtube_<key>` with every '-' turned into '_' (video ids often contain '-').
String ytElementId(String key) => 'youtube_${key.replaceAll('-', '_')}';

/// The frames of the player keyed [key] (the player screen keys its controller by
/// video id); none off the web or when the page can't be read.
List<PlayerFrame> _frames(String key) {
  try {
    return BrowserHost.instance?.framesWithElement(ytElementId(key)) ?? const [];
  } catch (_) {
    return const [];
  }
}

/// The frame with the IFrame API player keyed [key], or null if it isn't ready.
PlayerFrame? _player(String key) {
  final frames = _frames(key);
  if (frames.isEmpty) return null;
  try {
    return frames.first.hasPlayer ? frames.first : null;
  } catch (_) {
    return null;
  }
}

/// Calls `player.<method>(args...)` on the YouTube IFrame API player keyed [key].
/// Returns false if the player isn't there (yet), so the caller can fall back to
/// the plugin's bridge.
bool ytDirectCall(String key, String method, List<Object> args) {
  final p = _player(key);
  if (p == null) return false;
  try {
    if (!p.playerHas(method)) return false; // API not ready yet
    p.callPlayer(method, args);
    return true;
  } catch (_) {
    return false;
  }
}

/// Reads the state of the player keyed [key] straight from the IFrame API, for the
/// ad detector: `getPlayerState()`, `getCurrentTime()`, `getDuration()` and
/// `getVideoData().video_id`. Null if the player isn't ready.
({int state, double time, double duration, String videoId})? ytDirectRead(String key) {
  final p = _player(key);
  if (p == null) return null;
  try {
    double n(String m, double unknown) {
      final v = p.playerHas(m) ? p.callPlayer(m, const []) : null;
      return v is num ? v.toDouble() : unknown;
    }

    var id = '';
    if (p.playerHas('getVideoData')) {
      final v = p.callPlayer('getVideoData', const [], field: 'video_id');
      if (v is String) id = v;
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

/// Makes the YouTube iframe of the player keyed [key] ignore every touch and mouse
/// event, so YouTube never shows its own title bar, "More videos" row or logo in
/// response to a tap or hover (on iPhone Safari a tap otherwise reaches the iframe
/// even under Flutter's overlay). All input is handled by the app's own overlay.
void ytLockInput(String key) => ytSetInputLocked(key, true);

/// Locks ([locked] true, see [ytLockInput]) or unlocks the YouTube iframe's input.
/// Unlocked only while an ad plays, so its Skip button can be tapped.
void ytSetInputLocked(String key, bool locked) {
  for (final f in _frames(key)) {
    try {
      f.setPointerEvents(ytElementId(key), locked ? 'none' : 'auto');
    } catch (_) {}
  }
}

/// Tells the player page of the player keyed [key] whether an ad plays: YouTube's
/// UI then shows (its Skip button must be reachable), otherwise it stays out of
/// sight. See assets/player/player.html (stSetAd).
void ytSetAd(String key, bool ad) {
  for (final f in _frames(key)) {
    try {
      if (f.windowHas('stSetAd')) f.callWindow('stSetAd', [ad]);
    } catch (_) {}
  }
}
