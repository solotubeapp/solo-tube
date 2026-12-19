import 'package:flutter/services.dart';
import 'app_platform.dart';

/// [style] with the browser's address bar in [bar] on the web.
///
/// The web engine turns the status bar colour of the overlay style into the page's
/// theme-color meta, which Android Chrome (and Safari) paint the address bar with.
/// A transparent status bar (what edge to edge needs in the native apps) gave a
/// transparent meta, and a style with none (the player's, Clips') removed it, so
/// the bar never followed the app's theme (QA round 4 #19, round 5 Android L1).
SystemUiOverlayStyle withBrowserBar(SystemUiOverlayStyle style, Color bar, {bool? web}) => (web ?? AppPlatform.isWeb) ? style.copyWith(statusBarColor: bar) : style;
