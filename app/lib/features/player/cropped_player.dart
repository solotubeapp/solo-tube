import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

/// The player page Solo Tube loads instead of youtube_player_iframe's own: the same
/// page (same bridge, same placeholders) with YouTube's UI cropped out of sight.
///
/// YouTube's embedded player draws its title bar, channel avatar, "More videos"
/// row, logo and paid-promotion label along the player's top and bottom edges,
/// even with controls off, and centres the video inside the player. The page makes
/// the player taller than the video and shows only the video's 16:9 rectangle, so
/// that UI is drawn outside the visible area: nothing is laid over the picture.
/// See assets/player/player.html. During an ad the crop is lifted
/// ([cropScript]) so its Skip button can be reached.
const playerPageAsset = 'assets/player/player.html';

/// Fills the page's `<<name>>` placeholders, as youtube_player_iframe does.
@visibleForTesting
String fillPlayerPage(String page, Map<String, String> data) =>
    page.replaceAllMapped(RegExp(r'<<([a-zA-Z]+)>>'), (m) => data[m.group(1)] ?? m.group(0)!);

/// Script for the player page: crop on (YouTube's UI hidden) or off (ads).
String cropScript(bool on) => 'try{stSetCrop($on);}catch(e){}';

/// A [YoutubePlayerController] that loads [playerPageAsset].
class CroppedYoutubePlayerController extends YoutubePlayerController {
  CroppedYoutubePlayerController({super.params, super.key, AssetBundle? bundle}) : _bundle = bundle; // ignore: prefer_initializing_formals

  final AssetBundle? _bundle;

  @override
  Future<void> load({required YoutubePlayerParams params, String? baseUrl, String id = 'player'}) async {
    final page = await (_bundle ?? rootBundle).loadString(playerPageAsset);
    final platform = kIsWeb ? 'web' : defaultTargetPlatform.name.toLowerCase();
    await webViewController.loadHtmlString(
      fillPlayerPage(page, {
        'playerId': id,
        'pointerEvents': params.pointerEvents.name,
        'playerVars': params.toJson(),
        'platform': platform,
        'host': params.host,
        'videoStateUpdateInterval': params.videoStateUpdateInterval.toString(),
      }),
      baseUrl: baseUrl,
    );
  }
}
