import 'package:flutter_riverpod/flutter_riverpod.dart';

const _public = ['/welcome', '/onboarding', '/signin'];

/// Keeps learners who have not finished onboarding on the public screens, and
/// onboarded learners out of onboarding. A link opened before onboarding (a shared
/// /words or /watch/... link) is kept, and the end of onboarding opens it
/// ([takePending]) instead of Home.
class OnboardingGate {
  String? _pending;

  /// The link waiting for onboarding to finish, if any.
  String? get pending => _pending;

  /// Where to send [location] ([uri] is the full link, with its query), or null to
  /// stay.
  String? redirect({required String location, required String uri, required bool onboarded}) {
    if (!onboarded) {
      if (_public.any(location.startsWith)) return null;
      if (location != '/home' && location != '/') _pending = uri;
      return '/welcome';
    }
    if (location == '/welcome' || location.startsWith('/onboarding')) return '/home';
    return null;
  }

  /// Where to go once onboarding (or a sign-in that finds a finished profile) is
  /// done: the link kept by [redirect], once, else Home.
  String takePending() {
    final link = _pending;
    _pending = null;
    return link ?? '/home';
  }
}

final onboardingGateProvider = Provider<OnboardingGate>((ref) => OnboardingGate());
