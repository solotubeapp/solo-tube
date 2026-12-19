// The app's start (lib/bootstrap.dart, which main() calls): which repository,
// auth, push and growth links each kind of build gets, the guest merge left over
// from a sign-in, and the stop of a store build without Firebase.
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:solo_tube/app.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/auth/local_auth.dart';
import 'package:solo_tube/bootstrap.dart';
import 'package:solo_tube/core/device_identity.dart';
import 'package:solo_tube/core/growth.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/core/streak.dart';
import 'package:solo_tube/data/api_repository.dart';
import 'package:solo_tube/data/growth_repository.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/data/static_repository.dart';
import 'package:solo_tube/features/notifications/push_messaging.dart';
import 'package:solo_tube/main.dart' as app;
import 'package:solo_tube/models/explain_dictation.dart';
import 'package:solo_tube/models/learning.dart';
import 'package:solo_tube/models/premium.dart';
import 'package:solo_tube/widgets/config_error_app.dart';

import 'discover/fakes.dart' show FakePush;
import 'support/fake_browser.dart';
import 'support/fake_server.dart';
import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<Widget> ran;
  late FakeServer server;
  late FakeAuth auth;
  late FakePush push;
  var mergeCallbacks = <Future<void> Function(String)>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ran = [];
    server = FakeServer({'POST /v1/me/merge': (204, null)});
    auth = FakeAuth();
    push = FakePush(supported: true);
    mergeCallbacks = [];
  });

  List<String> routes() => [for (final r in server.requests) '${r.method} ${r.path}'];

  AppBoot boot({bool isStatic = false, bool firebase = true, bool release = false, DateTime Function()? now}) => AppBoot(
    isStatic: isStatic,
    releaseMode: release,
    installSecrets: () async => null,
    loadDevice: (local) async => DeviceIdentity(id: local.deviceId, key: local.deviceKey, platform: 'android', name: 'Pixel'),
    initFirebase: () async => firebase,
    firebaseAuth: (onMerge) {
      mergeCallbacks.add(onMerge);
      return auth;
    },
    firebasePush: () => push,
    apiDio: Dio()..httpClientAdapter = server,
    runApp: ran.add,
    now: now ?? DateTime.now,
  );

  Future<ProviderContainer> start(AppBoot b) async {
    final c = (await bootstrap(b))!;
    addTearDown(c.dispose);
    expect(ran.single, isA<UncontrolledProviderScope>());
    final scope = ran.single as UncontrolledProviderScope;
    expect(scope.container, same(c));
    expect(scope.child, isA<SoloTubeApp>());
    return c;
  }

  test('static preview: local guest, snapshot data, the preview\'s own links', () async {
    final c = await start(boot(isStatic: true));
    expect(c.read(authServiceProvider), isA<LocalAuthService>());
    expect(c.read(repositoryProvider), isA<StaticRepository>());
    expect(c.read(pushMessagingProvider), isA<NoPushMessaging>());
    final growth = c.read(growthRepositoryProvider) as StaticGrowthRepository;
    expect(growth.base, 'https://solotube-preview.web.app');
  });

  test('static preview on the web: links open the page it is served from', () async {
    useWeb(host: FakeBrowserHost(baseUri: 'https://preview.test/app/'));
    final c = await start(boot(isStatic: true));
    expect((c.read(growthRepositoryProvider) as StaticGrowthRepository).base, 'https://preview.test/app/');
  });

  test('API build with Firebase: its auth and push, the API repository and links', () async {
    final c = await start(boot());
    expect(c.read(authServiceProvider), same(auth));
    expect(c.read(pushMessagingProvider), same(push));
    final repo = c.read(repositoryProvider) as ApiRepository;
    expect(repo.device!.name, 'Pixel');
    expect(c.read(growthRepositoryProvider), isA<ApiGrowthRepository>());
    // Watch time saved by the player counts for the streak.
    repo.onWatched!(120);
    expect(c.read(streakProvider).watchSec.values.single, 120);
    // A guest merge after sign-in goes to the API.
    await mergeCallbacks.single('guest-tok');
    expect(server.only('POST /v1/me/merge').data, {'guest_token': 'guest-tok'});
  });

  test('API build on the web: no Firebase push there', () async {
    useWeb();
    final c = await start(boot());
    expect(c.read(pushMessagingProvider), isA<NoPushMessaging>());
  });

  test('a guest merge left from a recent sign-in is sent at start', () async {
    final local = await LocalStore.open();
    await local.setPendingMerge('left-tok');
    await start(boot());
    await until(() => server.requests.any((r) => r.path == '/v1/me/merge'));
    expect(server.only('POST /v1/me/merge').data, {'guest_token': 'left-tok'});
  });

  test('one older than the token lives is dropped', () async {
    final local = await LocalStore.open();
    await local.setPendingMerge('old-tok');
    await start(boot(now: () => DateTime.now().add(const Duration(hours: 1))));
    expect(server.requests.where((r) => r.path == '/v1/me/merge'), isEmpty);
    expect((await LocalStore.open()).pendingMerge, isNull);
  });

  test('a store build without Firebase stops with the configuration message', () async {
    expect(await bootstrap(boot(firebase: false, release: true)), isNull);
    expect(ran.single, isA<ConfigErrorApp>());
  });

  test('a debug build without Firebase runs as a dev guest on the API', () async {
    final c = await start(boot(firebase: false));
    expect(c.read(authServiceProvider), isA<LocalAuthService>());
    expect(c.read(repositoryProvider), isA<ApiRepository>());
    expect(c.read(pushMessagingProvider), isA<NoPushMessaging>());
  });

  test('a returning learner\'s profile is synced, and account changes reach push', () async {
    SharedPreferences.setMockInitialValues({'onboarded': true, 'native_lang': 'vi', 'level': 5.0});
    push.permitted = true;
    await start(boot());
    await until(() => routes().contains('PATCH /v1/me'));
    await until(() => routes().contains('PUT /v1/me/push-token')); // granted at start
    auth.switchTo(auth.state); // the auth stream starts with the current account
    await pumpEventQueue();
    final before = routes().where((r) => r == 'PUT /v1/me/push-token').length;
    auth.switchTo(const AuthState(AuthKind.account, uid: 'user-2'));
    // The push token moves to the new account.
    await until(() => routes().where((r) => r == 'PUT /v1/me/push-token').length > before);
  });

  test('a missing page is not fetched again; other errors keep the default retry', () {
    expect(appRetry(0, const NotFoundException()), isNull);
    expect(appRetry(0, StateError('x')), ProviderContainer.defaultRetry(0, StateError('x')));
    DioException status(int code) => DioException(
      requestOptions: RequestOptions(path: '/x'),
      response: Response<void>(requestOptions: RequestOptions(path: '/x'), statusCode: code),
    );
    // A refused request is not sent again and again (a 429 would only make it worse).
    for (final code in [400, 403, 404, 429]) {
      expect(appRetry(0, status(code)), isNull, reason: '$code');
    }
    for (final code in [408, 500, 503]) {
      expect(appRetry(0, status(code)), ProviderContainer.defaultRetry(0, status(code)), reason: '$code');
    }
    for (final refusal in <Object>[
      const PremiumRequiredException(),
      const TranslateLimitException(TranslationQuota(used: 20, limit: 20)),
      const DictationLimitException(DictationDay(day: '2026-12-19', used: 5, limit: 5, premium: false)),
      const WordLimitException(),
      const DeviceLimitException(DeviceList(devices: [], max: 2, removalsLeft: 3, thisDevice: DeviceAccess.ok)),
      const DeviceRemovalLimitException(),
    ]) {
      expect(appRetry(0, refusal), isNull, reason: '$refusal');
    }
    final offline = DioException(requestOptions: RequestOptions(path: '/x'), type: DioExceptionType.connectionError);
    expect(appRetry(0, offline), ProviderContainer.defaultRetry(0, offline));
  });

  testWidgets('main() starts the real build: no Firebase in a debug run, so a dev guest', (t) async {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    await t.runAsync(app.main);
    expect(find.byType(SoloTubeApp), findsOneWidget);
    final c = ProviderScope.containerOf(t.element(find.byType(SoloTubeApp)));
    expect(c.read(authServiceProvider), isA<LocalAuthService>());
    expect(c.read(repositoryProvider), isA<ApiRepository>());
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });
}

/// Waits (real time, at most 5 s) until [done] holds.
Future<void> until(bool Function() done) async {
  final end = DateTime.now().add(const Duration(seconds: 5));
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
