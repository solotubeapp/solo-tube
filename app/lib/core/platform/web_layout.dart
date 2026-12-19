import 'package:flutter/foundation.dart';

/// Web only: true while a video is shown in the fullscreen layout. The app then
/// drops its phone-width column so the video can use the whole window (iPad,
/// desktop); otherwise the app keeps phone width on wide windows.
final webFullWidth = ValueNotifier<bool>(false);
