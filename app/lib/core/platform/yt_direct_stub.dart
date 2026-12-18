/// Native builds talk to the player through youtube_player_iframe's bridge.
bool ytDirectCall(String videoId, String method, List<Object> args) => false;

/// Native builds: the player's controls are off and the overlay takes input.
void ytLockInput(String videoId) {}
