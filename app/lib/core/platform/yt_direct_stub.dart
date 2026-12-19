/// Native builds talk to the player through youtube_player_iframe's bridge.
bool ytDirectCall(String key, String method, List<Object> args) => false;

/// Native builds read the player through the bridge (see PlayerSession).
({int state, double time, double duration, String videoId})? ytDirectRead(String key) => null;

/// Native builds: the player's controls are off and the overlay takes input.
void ytLockInput(String key) {}

/// Native builds: see PlayerSession, which unlocks the webview page itself.
void ytSetInputLocked(String key, bool locked) {}

/// Native builds: see PlayerSession, which sets the crop in the webview page itself.
void ytSetCrop(String key, bool on) {}
