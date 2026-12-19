import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../core/platform/browser_history.dart';

/// Back from a screen that can also be the first page (opened from a shared link,
/// a bookmark or a reload): pops when there is a page to go back to, otherwise
/// goes to [fallback] so Back never dead-ends.
///
/// On the web the in-app Back is the browser's Back (QA round 4 #4): popping in the
/// router would add a new history entry for the page underneath, and Safari's Back
/// (or edge swipe) would then reopen the screen just left. The fallback replaces
/// the current entry for the same reason.
void popOrGo(BuildContext context, String fallback, {BrowserHistory? history}) {
  final h = history ?? BrowserHistory.platform();
  if (context.canPop()) {
    if (h != null) {
      h.back();
    } else {
      context.pop();
    }
  } else if (h != null) {
    Router.neglect(context, () => context.go(fallback));
  } else {
    context.go(fallback);
  }
}

/// [GoRouter.pushReplacement] that replaces the browser's history entry too (on the
/// web a plain pushReplacement adds one, so the browser's Back would reopen the
/// replaced page while the app's Back skips it).
void pushReplacementInHistory(BuildContext context, String location) {
  Router.neglect(context, () => context.pushReplacement(location));
}
