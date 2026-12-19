import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';
import '../../core/platform/app_platform.dart';

/// The player page Solo Tube loads instead of youtube_player_iframe's own: the same
/// page (same bridge, same placeholders) that keeps YouTube's own UI (title bar,
/// channel avatar, "More videos", share, logo, paid-promotion label) from showing,
/// even with controls off, without anything laid over the video:
///
/// * in the app (iOS and Android webviews) the page shares the player's origin, so
///   it turns that UI off inside the player's frame with a style;
/// * on the web the player is a cross-origin frame, so the page makes the player
///   taller than the video and shows only the video's 16:9 rectangle: that UI,
///   anchored to the player's top and bottom edges, falls outside the visible area.
///
/// See assets/player/player.html. During an ad both are lifted ([adScript]) so its
/// Skip button can be reached.
const playerPageAsset = 'assets/player/player.html';

/// Fills the page's `<<name>>` placeholders, as youtube_player_iframe does.
@visibleForTesting
String fillPlayerPage(String page, Map<String, String> data) =>
    page.replaceAllMapped(RegExp(r'<<([a-zA-Z]+)>>'), (m) => data[m.group(1)] ?? m.group(0)!);

/// Script for the player page: an ad plays (YouTube's UI shown) or not (hidden).
String adScript(bool ad) => 'try{stSetAd($ad);}catch(e){}';

/// A [YoutubePlayerController] that loads [playerPageAsset].
class CroppedYoutubePlayerController extends YoutubePlayerController {
  CroppedYoutubePlayerController({super.params, super.key, AssetBundle? bundle}) : _bundle = bundle; // ignore: prefer_initializing_formals

  final AssetBundle? _bundle;

  @override
  Future<void> load({required YoutubePlayerParams params, String? baseUrl, String id = 'player'}) async {
    final page = await (_bundle ?? rootBundle).loadString(playerPageAsset);
    final platform = AppPlatform.isWeb ? 'web' : defaultTargetPlatform.name.toLowerCase();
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
