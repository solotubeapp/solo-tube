import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

/// What the player draws over the YouTube iframe to keep YouTube's own UI out of
/// sight. Pure data, decided by [chromeMaskFor] and laid out by [ChromeBands].
@immutable
class ChromeMask {
  const ChromeMask({this.thumbnail = false, this.top = false, this.bottom = false, this.dim = false});

  /// Nothing over the picture.
  static const none = ChromeMask();

  /// The video's thumbnail over the whole box (YouTube's cued and end screens).
  final bool thumbnail;

  /// A band over YouTube's top bar: channel avatar, title, channel name, and the
  /// "paid promotion" label.
  final bool top;

  /// A band over YouTube's bottom row: link button, "More videos" with its
  /// thumbnail, YouTube logo.
  final bool bottom;

  /// A dim scrim over the picture between the bands, for the paused look (our play
  /// button sits on it and hides YouTube's own).
  final bool dim;

  bool get isNone => !thumbnail && !top && !bottom && !dim;

  @override
  bool operator ==(Object other) =>
      other is ChromeMask &&
      other.thumbnail == thumbnail &&
      other.top == top &&
      other.bottom == bottom &&
      other.dim == dim;

  @override
  int get hashCode => Object.hash(thumbnail, top, bottom, dim);

  @override
  String toString() =>
      'ChromeMask(${[if (thumbnail) 'thumbnail', if (top) 'top', if (bottom) 'bottom', if (dim) 'dim'].join(', ')})';
}

/// The owner's rule: YouTube's title, avatar, "More videos", link button and logo
/// are never visible, in any state. Within that rule this covers as little as it
/// can. When YouTube shows its UI (iPhone Safari, mobile player, controls=0):
///
/// * before the first play and at the end: its cued and end screens fill the box,
///   so the video's thumbnail covers it all;
/// * for a few seconds after playback starts, resumes or seeks ([recentlySeeked]),
///   and while buffering: top bar and bottom row, so both bands;
/// * while paused: both, for as long as it stays paused, so both bands and a dimmed
///   frame under our own play button;
/// * during the first seconds of the first play ([firstStartTop]): the "includes paid
///   promotion" label, top-left, so the top band only;
/// * while playing otherwise: nothing (taps never reach the iframe, see
///   ytLockInput), so nothing is drawn;
/// * during an ad ([ad]): YouTube's ad UI, whose Skip button the user must reach,
///   so nothing is drawn.
///
/// Cued or unstarted after a start (a failed start, a new cue) gets the thumbnail
/// again; any other state (unknown) gets both bands: when unsure, cover.
ChromeMask chromeMaskFor({
  required PlayerState state,
  required bool started,
  required bool recentlySeeked,
  required bool firstStartTop,
  bool ad = false,
}) {
  // An ad plays (or pauses, or buffers); in a cued or unstarted player there is no
  // ad UI to reach, whatever the detector believes.
  if (ad && state != PlayerState.cued && state != PlayerState.unStarted) return ChromeMask.none;
  // YouTube's cued screen (big play button, gradient) also comes back when a start
  // fails or the video is cued again, so cued and unstarted always get the thumbnail.
  if (!started || state == PlayerState.ended || state == PlayerState.cued || state == PlayerState.unStarted) {
    return const ChromeMask(thumbnail: true);
  }
  switch (state) {
    case PlayerState.playing:
      if (recentlySeeked) return const ChromeMask(top: true, bottom: true);
      if (firstStartTop) return const ChromeMask(top: true);
      return ChromeMask.none;
    case PlayerState.paused:
      return const ChromeMask(top: true, bottom: true, dim: true);
    default:
      return const ChromeMask(top: true, bottom: true);
  }
}

/// Sizes of the bands for a player box, from YouTube's measured UI.
///
/// Measured on iPhone Safari (mobile player, 2026-12):
/// * the owner's screenshot (IMG_7128, a 430x242 pt box, 3x): avatar and title end
///   154 px = 51 pt below the box top; the "More videos" row starts 179 px = 60 pt
///   above the box bottom;
/// * the WebKit gate's element list (402x226 pt box): `ytmVideoInfoHost` ends at
///   0.23 x 226 = 52 pt; the bottom row buttons start 0.265 x 226 = 60 pt above
///   the bottom.
/// The same sizes in points at two box heights: YouTube's UI has a fixed size in
/// CSS pixels there. So a band is the measured height plus [margin] points; for
/// boxes taller than the phone portrait ones (landscape fullscreen, tablets),
/// where no measurement exists yet, the band also keeps at least the measured
/// share of the box in case YouTube scales its UI up. The fade lies inside the
/// picture side of the band, beyond the opaque part, so it never uncovers
/// anything.
class ChromeBands {
  const ChromeBands._();

  /// YouTube's top bar height, in logical pixels.
  static const topUi = 52.0;

  /// YouTube's bottom row height, in logical pixels.
  static const bottomUi = 60.0;

  /// The box height of the portrait measurement: shares for taller boxes.
  static const _measuredBoxHeight = 242.0;

  /// Safety margin beyond YouTube's UI, opaque.
  static const margin = 3.0;

  /// Length of the soft inner edge, beyond the opaque part.
  static const fade = 10.0;

  /// Height of the opaque top band for a box [boxHeight] tall.
  static double top(double boxHeight) => _band(topUi, boxHeight);

  /// Height of the opaque bottom band for a box [boxHeight] tall.
  static double bottom(double boxHeight) => _band(bottomUi, boxHeight);

  static double _band(double ui, double h) {
    if (h <= 0) return 0;
    final scaled = ui / _measuredBoxHeight * h;
    return math.min(h / 2, math.max(ui, scaled) + margin);
  }
}
