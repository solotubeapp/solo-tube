import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

/// Back from a screen that can also be the first page (opened from a shared link,
/// a bookmark or a reload): pops when there is a page to go back to, otherwise
/// goes to [fallback] so Back never dead-ends.
void popOrGo(BuildContext context, String fallback) {
  if (context.canPop()) {
    context.pop();
  } else {
    context.go(fallback);
  }
}
