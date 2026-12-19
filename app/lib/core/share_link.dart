import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'platform/web_share.dart';
import 'platform/app_platform.dart';

/// What happened when the learner shared something.
enum ShareOutcome {
  /// The system share sheet opened (or the learner closed it).
  shared,

  /// No share sheet here: the text and link were copied instead.
  copied,

  /// Neither worked (no share sheet and no clipboard access).
  failed,
}

/// Shares [text] and [url] the same way everywhere in the app: the system share
/// sheet (the Web Share API in a browser), else a copy to the clipboard, never a
/// mail draft. Callers tell the learner about [ShareOutcome.copied] and
/// [ShareOutcome.failed] (see [showShareOutcome]).
Future<ShareOutcome> shareLink({required String title, required String text, String url = '', Rect? origin}) async {
  final full = url.isEmpty ? text : '$text\n$url';
  if (AppPlatform.isWeb) {
    if (await webShare(title: title, text: text, url: url)) return ShareOutcome.shared;
  } else {
    try {
      await SharePlus.instance.share(ShareParams(text: full, subject: title, sharePositionOrigin: origin));
      return ShareOutcome.shared;
    } catch (_) {
      // No share sheet: copy instead.
    }
  }
  try {
    await Clipboard.setData(ClipboardData(text: full));
    return ShareOutcome.copied;
  } catch (_) {
    // Clipboard access denied (browser permission) or unavailable.
    return ShareOutcome.failed;
  }
}

/// Tells the learner that the link was copied, or that sharing did not work.
void showShareOutcome(BuildContext context, ShareOutcome outcome) {
  if (!context.mounted || outcome == ShareOutcome.shared) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(outcome == ShareOutcome.copied ? 'Link copied' : "Couldn't share or copy the link on this device.")));
}
