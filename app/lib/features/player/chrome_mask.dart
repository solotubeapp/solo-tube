import 'package:youtube_player_iframe/youtube_player_iframe.dart';

/// Whether the video's own thumbnail covers the player.
///
/// YouTube's title bar, "More videos" row, logo and paid-promotion label are kept
/// out of sight by the player page itself (assets/player/player.html crops them
/// off, see CroppedYoutubePlayerController), so nothing is drawn over a playing or
/// paused video. Two YouTube screens fill the whole player instead and cannot be
/// cropped: the cued screen (before the first play, and again when a start fails
/// or the video is cued anew) with its big play button, and the end screen with
/// its grid of other videos. Over those the thumbnail is shown.
///
/// An ad is YouTube's to show (its Skip button must be reachable), so an ad that
/// plays, pauses or buffers is never covered; a cued or unstarted player has no ad
/// UI, whatever the detector believes.
bool coverWithThumbnail({required PlayerState state, required bool started, bool ad = false}) {
  final cuedScreen = state == PlayerState.cued || state == PlayerState.unStarted;
  if (ad && !cuedScreen) return false;
  return !started || cuedScreen || state == PlayerState.ended;
}
