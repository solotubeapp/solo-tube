import 'package:flutter_riverpod/flutter_riverpod.dart';

const _public = ['/welcome', '/onboarding', '/signin'];

/// The first screen of the first run: the native language picker. Welcome and the
/// rest of onboarding then speak that language ([OnboardingStrings]).
const languagePickerPath = '/onboarding/language';

/// Keeps learners who have not finished onboarding on the public screens, and
/// onboarded learners out of onboarding. A link opened before onboarding (a shared
/// /words or /watch/... link) is kept, and the end of onboarding opens it
/// ([takePending]) instead of Home.
///
/// The first run starts on the language picker; once a language is chosen it
/// starts on Welcome, and Welcome and the steps after it are only open then (they
/// are written in that language).
class OnboardingGate {
  String? _pending;

  /// The link waiting for onboarding to finish, if any.
  String? get pending => _pending;

  /// Where to send [location] ([uri] is the full link, with its query), or null to
  /// stay. [languageChosen]: the learner has picked their native language.
  String? redirect({required String location, required String uri, required bool onboarded, required bool languageChosen}) {
    if (!onboarded) {
      if (location == languagePickerPath || location.startsWith('/signin')) return null;
      if (_public.any(location.startsWith)) return languageChosen ? null : languagePickerPath;
      if (location != '/home' && location != '/') {
        _pending = uri;
        _returnAt = null;
      }
      return languageChosen ? '/welcome' : languagePickerPath;
    }
    if (location == '/welcome' || location.startsWith('/onboarding')) return '/home';
    return null;
  }

  /// Where to go once onboarding (or a sign-in that finds a finished profile) is
  /// done: the link kept by [redirect] or [returnAfterSignIn], once, else Home.
  String takePending() {
    final link = _pending;
    final at = _returnAt;
    _pending = null;
    _returnAt = null;
    // A screen that asked to be reopened after sign-in only counts for a while: a
    // sign-in much later (the learner gave up on it) starts from Home.
    if (at != null && _now().difference(at) > returnWindow) return '/home';
    return link ?? '/home';
  }

  /// A screen sent the learner to sign in (the email flow leaves it): reopen [uri]
  /// once they are signed in (review #30: the Premium purchase continues).
  void returnAfterSignIn(String uri) {
    _pending = uri;
    _returnAt = _now();
  }

  DateTime? _returnAt;
  static const returnWindow = Duration(minutes: 15);

  /// The clock (tests).
  DateTime Function() clock = DateTime.now;
  DateTime _now() => clock();
}

final onboardingGateProvider = Provider<OnboardingGate>((ref) => OnboardingGate());
