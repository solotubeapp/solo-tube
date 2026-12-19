import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/onboarding_gate.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/auth/otp_screen.dart';
import 'package:solo_tube/features/auth/sign_in_screen.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../support/fakes.dart';
import '../support/harness.dart' show loadFonts;

const _account = AuthState(AuthKind.account, uid: 'u1', email: 'a@b.c');

/// Sign-in methods whose outcome each test decides.
class _Auth extends FakeAuth {
  Object? appleResult; // an exception to throw, else signs in
  Object? emailStartError;
  Object? verifyError;
  final started = <String>[];
  final verified = <(String, String)>[];
  int guests = 0;

  @override
  Future<void> signInWithApple() async {
    final r = appleResult;
    if (r != null) throw r;
    switchTo(_account);
  }

  @override
  Future<void> startEmail(String email) async {
    started.add(email);
    final e = emailStartError;
    if (e != null) throw e;
  }

  @override
  Future<void> verifyEmail(String email, String code) async {
    verified.add((email, code));
    final e = verifyError;
    if (e != null) throw e;
    switchTo(_account);
  }

  @override
  Future<void> ensureGuest() async => guests++;
}

/// GET /v1/me for the account that signs in.
class _Repo extends FakeRepo {
  UserProfile? profile;
  @override
  Future<UserProfile> me() async => profile ?? (throw offlineError());
  @override
  Future<UserProfile> updateProfile({String? nativeLang, double? level, List<int>? topics, bool onboarded = false}) async =>
      UserProfile(id: 'u1', isAnonymous: false, nativeLang: nativeLang ?? 'vi', level: level ?? 5, topics: topics ?? const [], onboarded: onboarded);
}

class _Env {
  _Env(this.container, this.auth, this.repo, this.router, this.local);
  final ProviderContainer container;
  final _Auth auth;
  final _Repo repo;
  final GoRouter router;
  final LocalStore local;
  String get location => router.routerDelegate.currentConfiguration.uri.toString();
}

Future<_Env> _pump(
  WidgetTester tester, {
  String start = '/signin',
  bool onboarded = false,
  String? pending,
  List<String> stack = const [],
  Map<String, Object> prefs = const {},
}) async {
  await tester.runAsync(loadFonts);
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({'onboarded': onboarded, ...prefs});
  final local = LocalStore(await SharedPreferences.getInstance());
  final auth = _Auth()
    ..offersApple = true
    ..offersGoogle = true
    ..offersEmail = true;
  final repo = _Repo();
  final container = ProviderContainer(
    overrides: [localStoreProvider.overrideWithValue(local), authServiceProvider.overrideWithValue(auth), repositoryProvider.overrideWithValue(repo)],
  );
  addTearDown(container.dispose);
  if (pending != null) container.read(onboardingGateProvider).returnAfterSignIn(pending);
  Widget page(String name) => Scaffold(body: Text('route:$name'));
  final router = GoRouter(
    initialLocation: stack.isEmpty ? start : stack.first,
    routes: [
      GoRoute(path: '/signin', builder: (_, _) => const SignInScreen()),
      GoRoute(path: '/signin/code', builder: (_, s) => OtpScreen(email: s.extra as String? ?? 'a@b.c')),
      GoRoute(path: '/welcome', builder: (_, _) => page('welcome')),
      GoRoute(path: '/home', builder: (_, _) => page('home')),
      GoRoute(path: '/profile', builder: (_, _) => page('profile')),
      GoRoute(path: '/premium', builder: (_, _) => page('premium')),
      GoRoute(path: '/onboarding/level', builder: (_, _) => page('level')),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(theme: buildTheme(Brightness.dark), routerConfig: router),
    ),
  );
  for (final s in stack.skip(1)) {
    router.push(s);
    await tester.pumpAndSettle();
  }
  await tester.pumpAndSettle();
  return _Env(container, auth, repo, router, local);
}

void main() {
  group('sign-in screen', () {
    testWidgets('Apple sign-in of a finished profile goes to the waiting link', (tester) async {
      final env = await _pump(tester, onboarded: true, pending: '/premium');
      env.repo.profile = const UserProfile(id: 'u1', isAnonymous: false, nativeLang: 'ja', level: 6, topics: [1, 2, 3], onboarded: true);
      await tester.tap(find.text('Continue with Apple'));
      await tester.pumpAndSettle();
      expect(find.text('route:premium'), findsOneWidget);
      expect(env.local.nativeLang, 'ja', reason: 'the account\'s profile is adopted');
    });

    testWidgets('an account already onboarded elsewhere finishes onboarding here', (tester) async {
      final env = await _pump(tester);
      env.repo.profile = const UserProfile(id: 'u1', isAnonymous: false, nativeLang: 'vi', level: 4, topics: [1, 2, 3], onboarded: true);
      await tester.tap(find.text('Continue with Apple'));
      await tester.pumpAndSettle();
      expect(find.text('route:home'), findsOneWidget);
      expect(env.local.onboarded, isTrue);
    });

    testWidgets('a new account (or no profile reachable) goes to onboarding', (tester) async {
      await _pump(tester);
      await tester.tap(find.text('Continue with Apple'));
      await tester.pumpAndSettle();
      expect(find.text('route:level'), findsOneWidget);
    });

    testWidgets('sign-in errors are shown; unexpected ones with a generic message', (tester) async {
      final env = await _pump(tester);
      env.auth.appleResult = const AuthException('Apple sign-in failed. Please try again.');
      await tester.tap(find.text('Continue with Apple'));
      await tester.pumpAndSettle();
      expect(find.text('Apple sign-in failed. Please try again.'), findsOneWidget);

      env.auth.appleResult = StateError('boom');
      await tester.tap(find.text('Continue with Apple'));
      await tester.pumpAndSettle();
      expect(find.text('Something went wrong. Please try again.'), findsOneWidget);
      expect(find.text('Apple sign-in failed. Please try again.'), findsNothing, reason: 'the old error is cleared');
    });

    testWidgets('a cancelled Google sign-in stays here quietly', (tester) async {
      await _pump(tester);
      await tester.tap(find.text('Continue with Google'));
      await tester.pumpAndSettle();
      expect(find.byType(SignInScreen), findsOneWidget);
      expect(find.textContaining('went wrong'), findsNothing);
    });

    testWidgets('email: a bad address is refused before anything is sent', (tester) async {
      final env = await _pump(tester);
      await tester.enterText(find.byType(TextField), 'not-an-email');
      await tester.tap(find.text('Send me a 6-digit code'));
      await tester.pump();
      expect(find.text('Please enter a valid email address.'), findsOneWidget);
      expect(env.auth.started, isEmpty);
    });

    testWidgets('email: the code is sent and the code screen opens (keyboard send works too)', (tester) async {
      final env = await _pump(tester);
      await tester.enterText(find.byType(TextField), '  minh@example.com ');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();
      expect(env.auth.started, ['minh@example.com']);
      expect(find.byType(OtpScreen), findsOneWidget);
      expect(find.textContaining('minh@example.com'), findsOneWidget);
    });

    testWidgets('email: a failure to send stays on the form with the reason', (tester) async {
      final env = await _pump(tester);
      env.auth.emailStartError = const AuthException('Too many tries. Please wait a few minutes.');
      await tester.enterText(find.byType(TextField), 'minh@example.com');
      await tester.tap(find.text('Send me a 6-digit code'));
      await tester.pumpAndSettle();
      expect(find.text('Too many tries. Please wait a few minutes.'), findsOneWidget);
      expect(find.byType(OtpScreen), findsNothing);
    });

    testWidgets('guest from the start: a guest identity, then onboarding', (tester) async {
      final env = await _pump(tester);
      await tester.tap(find.text('Continue as guest'));
      await tester.pumpAndSettle();
      expect(env.auth.guests, 1);
      expect(find.text('route:level'), findsOneWidget);
    });

    testWidgets('guest when opened from a screen: back to it', (tester) async {
      await _pump(tester, onboarded: true, stack: ['/profile', '/signin']);
      await tester.tap(find.text('Continue as guest'));
      await tester.pumpAndSettle();
      expect(find.text('route:profile'), findsOneWidget);
    });

    testWidgets('guest with a finished profile and nothing to go back to: the waiting link', (tester) async {
      await _pump(tester, onboarded: true, pending: '/premium');
      await tester.tap(find.text('Continue as guest'));
      await tester.pumpAndSettle();
      expect(find.text('route:premium'), findsOneWidget);
    });

    testWidgets('back goes to welcome when there is nothing to pop', (tester) async {
      await _pump(tester);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('route:welcome'), findsOneWidget);
    });

    testWidgets('no sign-in methods: the preview note, guest only', (tester) async {
      final env = await _pump(tester);
      env.auth
        ..offersApple = false
        ..offersGoogle = false
        ..offersEmail = false;
      // Rebuild with the methods gone.
      env.container.invalidate(authServiceProvider);
      env.router.go('/home');
      await tester.pumpAndSettle();
      env.router.go('/signin');
      await tester.pumpAndSettle();
      expect(find.textContaining('not available in this preview'), findsOneWidget);
      expect(find.text('Continue with Google'), findsNothing);
      expect(find.byType(TextField), findsNothing);
    });
  });

  group('in the learner\'s language during onboarding', () {
    const vi = {'native_lang': 'vi', 'native_lang_chosen': true};

    testWidgets('sign-in from Welcome: Vietnamese, legal line included', (tester) async {
      final env = await _pump(tester, prefs: vi);
      expect(find.text('Lưu tiến độ học'), findsOneWidget);
      expect(find.text('Tiếp tục với Apple'), findsOneWidget);
      expect(find.text('Tiếp tục với Google'), findsOneWidget);
      expect(find.text('hoặc dùng email'), findsOneWidget);
      expect(find.text('Tiếp tục với tư cách khách'), findsOneWidget);
      expect(find.textContaining('Khi tiếp tục, bạn đồng ý với Điều khoản và Chính sách quyền riêng tư.', findRichText: true), findsOneWidget);
      expect(find.byTooltip('Quay lại'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.enterText(find.byType(TextField), 'nope');
      await tester.tap(find.text('Gửi mã 6 chữ số cho tôi'));
      await tester.pump();
      expect(find.text('Vui lòng nhập địa chỉ email hợp lệ.'), findsOneWidget);

      env.auth.appleResult = StateError('boom');
      await tester.tap(find.text('Tiếp tục với Apple'));
      await tester.pumpAndSettle();
      expect(find.text('Đã có lỗi xảy ra. Vui lòng thử lại.'), findsOneWidget);
    });

    testWidgets('the code screen too', (tester) async {
      final env = await _pump(tester, prefs: vi, stack: ['/signin', '/signin/code']);
      expect(find.text('Nhập mã xác minh'), findsOneWidget);
      expect(find.textContaining('Chúng tôi đã gửi mã 6 chữ số đến a@b.c'), findsOneWidget);
      expect(find.text('Xác minh'), findsOneWidget);
      await tester.tap(find.text('Chưa nhận được mã? Gửi lại'));
      await tester.pump();
      expect(find.text('Đã gửi mã mới'), findsOneWidget);
      env.auth.verifyError = StateError('x');
      await tester.enterText(find.byType(TextField), '000000');
      await tester.pumpAndSettle();
      expect(find.text('Đã có lỗi xảy ra. Vui lòng thử lại.'), findsOneWidget);
    });

    testWidgets('after onboarding the sign-in screen is the app\'s English', (tester) async {
      await _pump(tester, onboarded: true, prefs: vi);
      expect(find.text('Save your progress'), findsOneWidget);
      expect(find.text('Continue as guest'), findsOneWidget);
    });

    testWidgets('no language chosen yet (a sign-in link opened first): English', (tester) async {
      await _pump(tester, prefs: {'native_lang': 'vi'});
      expect(find.text('Save your progress'), findsOneWidget);
    });

    testWidgets('320 wide at 130%: the Vietnamese sign-in screen fits', (tester) async {
      tester.view.physicalSize = const Size(320 * 3, 568 * 3);
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _pump(tester, prefs: vi);
      tester.view.physicalSize = const Size(320 * 3, 568 * 3);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Tiếp tục với tư cách khách'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('code screen', () {
    Future<_Env> pumpCode(WidgetTester tester) => _pump(tester, stack: ['/signin', '/signin/code']);

    testWidgets('six digits verify on their own; letters are ignored', (tester) async {
      final env = await pumpCode(tester);
      await tester.enterText(find.byType(TextField), '12ab34');
      await tester.pump();
      expect(env.auth.verified, isEmpty);
      await tester.enterText(find.byType(TextField), '123456');
      await tester.pumpAndSettle();
      expect(env.auth.verified, [('a@b.c', '123456')]);
      expect(find.text('route:level'), findsOneWidget);
    });

    testWidgets('Verify does nothing until there are six digits', (tester) async {
      final env = await pumpCode(tester);
      await tester.enterText(find.byType(TextField), '123');
      await tester.tap(find.text('Verify'));
      await tester.pump();
      expect(env.auth.verified, isEmpty);
    });

    testWidgets('a wrong code shows why; an unexpected failure a generic message', (tester) async {
      final env = await pumpCode(tester);
      env.auth.verifyError = const AuthException('That code is wrong or has expired.');
      await tester.enterText(find.byType(TextField), '000000');
      await tester.pumpAndSettle();
      expect(find.text('That code is wrong or has expired.'), findsOneWidget);

      env.auth.verifyError = StateError('x');
      await tester.tap(find.text('Verify'));
      await tester.pumpAndSettle();
      expect(find.text('Something went wrong. Please try again.'), findsOneWidget);
    });

    testWidgets('resend: a new code, or the reason it could not be sent', (tester) async {
      final env = await pumpCode(tester);
      await tester.tap(find.text("Didn't get it? Send again"));
      await tester.pump();
      expect(find.text('New code sent'), findsOneWidget);
      expect(env.auth.started, ['a@b.c']);

      env.auth.emailStartError = const AuthException('Too many tries. Please wait a few minutes.');
      await tester.tap(find.text("Didn't get it? Send again"));
      await tester.pump();
      expect(find.text('Too many tries. Please wait a few minutes.'), findsOneWidget);
    });

    testWidgets('back returns to the sign-in screen', (tester) async {
      await pumpCode(tester);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(SignInScreen), findsOneWidget);
    });
  });
}
