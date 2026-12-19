import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/config.dart';
import '../../core/providers.dart';
import '../../theme/seasonal.dart';
import '../../core/platform/app_platform.dart';
import '../../core/platform/browser_host.dart';

/// Seasonal themes (wave 3): which pack Home shows, and the learner's switches.
///
/// The pack comes from the server (API: GET /v1/config/theme, public and CDN-cached;
/// static preview: data/theme.json, a schedule resolved by date on the device). The
/// last answer is kept on the device and used, inside its window only, when the
/// server can't be reached; with nothing cached there is no theme.

/// Settings > App > "Seasonal themes" and "Effects". Saved on the device and mirrored
/// to the account settings.
@immutable
class SeasonalPrefs {
  const SeasonalPrefs({this.themes = true, this.effects = true});
  final bool themes, effects;
}

class SeasonalPrefsNotifier extends Notifier<SeasonalPrefs> {
  static const themesKey = 'seasonal_themes', effectsKey = 'seasonal_effects';

  @override
  SeasonalPrefs build() {
    final s = ref.read(localStoreProvider).settings;
    return SeasonalPrefs(themes: s[themesKey] as bool? ?? true, effects: s[effectsKey] as bool? ?? true);
  }

  Future<void> setThemes(bool on) => _set(themesKey, on, SeasonalPrefs(themes: on, effects: state.effects));
  Future<void> setEffects(bool on) => _set(effectsKey, on, SeasonalPrefs(themes: state.themes, effects: on));

  Future<void> _set(String key, bool on, SeasonalPrefs next) async {
    state = next;
    await ref.read(localStoreProvider).mergeSettings({key: on});
    try {
      await ref.read(repositoryProvider).updateSettings({key: on});
    } catch (_) {
      // Offline or signed out: the device keeps the choice.
    }
  }
}

final seasonalPrefsProvider = NotifierProvider<SeasonalPrefsNotifier, SeasonalPrefs>(SeasonalPrefsNotifier.new);

/// One answer of the theme config.
class SeasonalFetch {
  const SeasonalFetch({this.packs = const [], this.etag, this.notModified = false, this.refresh = const Duration(hours: 6)});

  /// The packs it lists: the active one (API) or the schedule (static).
  final List<SeasonalPack> packs;
  final String? etag;

  /// The cached answer is still current (HTTP 304).
  final bool notModified;

  /// When to ask again.
  final Duration refresh;
}

/// Where the theme config comes from.
abstract interface class SeasonalSource {
  Future<SeasonalFetch> fetch({String? etag});
}

/// GET /v1/config/theme without credentials (the answer is the same for everyone, so
/// CDNs and HTTP caches can share it); revalidates with the last ETag.
class ApiSeasonalSource implements SeasonalSource {
  ApiSeasonalSource({Dio? dio})
    : _dio = dio ?? Dio(BaseOptions(baseUrl: AppConfig.apiBase, connectTimeout: const Duration(seconds: 8), receiveTimeout: const Duration(seconds: 10)));
  final Dio _dio;

  @override
  Future<SeasonalFetch> fetch({String? etag}) async {
    final r = await _dio.get<Map<String, dynamic>>(
      '/v1/config/theme',
      options: Options(headers: {'If-None-Match': ?etag}, validateStatus: (s) => s == 200 || s == 304),
    );
    final refresh = Duration(seconds: ((r.data?['refresh_sec'] as num?)?.toInt() ?? 6 * 3600).clamp(600, 24 * 3600));
    if (r.statusCode == 304) return SeasonalFetch(etag: etag, notModified: true, refresh: refresh);
    final pack = SeasonalPack.fromJson(r.data?['pack']);
    return SeasonalFetch(packs: [?pack], etag: r.headers.value('etag'), refresh: refresh);
  }
}

/// data/theme.json of the static preview: {enabled, effects, packs: [windows...]}.
class StaticSeasonalSource implements SeasonalSource {
  StaticSeasonalSource({Dio? dio, String? base}) : _dio = dio ?? Dio(), _base = base ?? AppConfig.staticBase;
  final Dio _dio;
  final String _base;

  @override
  Future<SeasonalFetch> fetch({String? etag}) async {
    final r = await _dio.get<dynamic>('$_base/theme.json', options: Options(responseType: ResponseType.plain));
    final j = jsonDecode(r.data as String);
    if (j is! Map || j['enabled'] == false) return const SeasonalFetch();
    final effects = j['effects'] != false;
    return SeasonalFetch(packs: [for (final p in (j['packs'] as List? ?? const [])) ?SeasonalPack.fromJson(p, effectsAllowed: effects)]);
  }
}

final seasonalSourceProvider = Provider<SeasonalSource>((ref) => AppConfig.isStatic ? StaticSeasonalSource() : ApiSeasonalSource());

/// The clock the theme is resolved with (tests pin it).
final seasonalClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// `?theme=tet` (or `?theme=none`) on the web: forces a pack for a visual check. Only
/// in debug builds and the static preview, never in a production build.
final seasonalPreviewProvider = Provider<String?>((ref) {
  if (!AppPlatform.isWeb || !(kDebugMode || AppConfig.isStatic || const bool.fromEnvironment('THEME_PREVIEW'))) return null;
  final v = Uri.tryParse(BrowserHost.instance?.locationHref ?? '')?.queryParameters['theme'] ?? '';
  return v.isEmpty ? null : v;
});

@immutable
class SeasonalState {
  const SeasonalState({this.packs = const [], this.etag, this.fetchedAt, this.tick = 0});
  final List<SeasonalPack> packs;
  final String? etag;
  final DateTime? fetchedAt;

  /// Bumped when a window opens or closes, so the active pack is resolved again.
  final int tick;

  SeasonalState copyWith({List<SeasonalPack>? packs, String? etag, DateTime? fetchedAt, int? tick}) =>
      SeasonalState(packs: packs ?? this.packs, etag: etag ?? this.etag, fetchedAt: fetchedAt ?? this.fetchedAt, tick: tick ?? this.tick);
}

class SeasonalThemeNotifier extends Notifier<SeasonalState> {
  static const cacheKey = 'seasonal_cache';

  /// Coming back to the app after this long asks the server again (or sooner when the
  /// server's refresh_sec is shorter): a pack switched off remotely must not wait for
  /// the next cold start.
  static const resumeAfter = Duration(minutes: 15);

  Timer? _boundary, _poll;
  AppLifecycleListener? _life;
  Duration _refresh = const Duration(hours: 6);
  bool _loading = false;

  @override
  SeasonalState build() {
    ref.onDispose(() {
      _boundary?.cancel();
      _poll?.cancel();
      _life?.dispose();
    });
    _life = AppLifecycleListener(onResume: resumed, onHide: () => _poll?.cancel());
    final cached = _readCache();
    Future.microtask(refresh);
    _armBoundary(cached.packs);
    return cached;
  }

  SeasonalState _readCache() {
    final raw = ref.read(localStoreProvider).settings[cacheKey];
    if (raw is! Map) return const SeasonalState();
    return SeasonalState(
      packs: [for (final p in (raw['packs'] as List? ?? const [])) ?SeasonalPack.fromJson(p, effectsAllowed: (p as Map)['effects'] != false)],
      etag: raw['etag'] as String?,
      fetchedAt: DateTime.tryParse(raw['fetched_at'] as String? ?? ''),
    );
  }

  /// The app came back to the foreground.
  void resumed() => refresh(ifOlderThan: _refresh < resumeAfter ? _refresh : resumeAfter);

  /// Fetches the config (or revalidates the cached one). Failures keep the cache.
  /// While a pack is listed, the app asks again every refresh_sec (30 minutes from the
  /// API while a pack shows), so the server's kill switch reaches running apps.
  Future<void> refresh({Duration? ifOlderThan}) async {
    final now = ref.read(seasonalClockProvider)();
    if (_loading) return;
    if (ifOlderThan != null && state.fetchedAt != null && now.difference(state.fetchedAt!) < ifOlderThan) return;
    _loading = true;
    try {
      final f = await ref.read(seasonalSourceProvider).fetch(etag: state.packs.isEmpty ? null : state.etag);
      _refresh = f.refresh;
      final packs = f.notModified ? state.packs : f.packs;
      state = SeasonalState(packs: packs, etag: f.notModified ? state.etag : f.etag, fetchedAt: now, tick: state.tick);
      _armBoundary(packs);
      await ref.read(localStoreProvider).mergeSettings({
        cacheKey: {
          'packs': [for (final p in packs) p.toJson()],
          'etag': state.etag,
          'fetched_at': now.toUtc().toIso8601String(),
        },
      });
    } catch (_) {
      // Offline or server down: keep the last pack (shown only inside its window).
    } finally {
      _loading = false;
      if (ref.mounted) _armPoll();
    }
  }

  void _armPoll() {
    _poll?.cancel();
    _poll = state.packs.isEmpty ? null : Timer(_refresh, refresh);
  }

  /// Re-resolves the active pack when the next window opens or closes (capped at a day:
  /// timers far ahead are pointless, the app is rarely open that long).
  void _armBoundary(List<SeasonalPack> packs) {
    _boundary?.cancel();
    final now = ref.read(seasonalClockProvider)();
    DateTime? next;
    for (final p in packs) {
      for (final t in [p.startsAt, p.endsAt]) {
        if (t.isAfter(now) && (next == null || t.isBefore(next))) next = t;
      }
    }
    if (next == null) return;
    final wait = next.difference(now) + const Duration(seconds: 1);
    if (wait > const Duration(days: 1)) return;
    _boundary = Timer(wait, () {
      state = state.copyWith(tick: state.tick + 1);
      _armBoundary(state.packs);
    });
  }
}

final seasonalThemeProvider = NotifierProvider<SeasonalThemeNotifier, SeasonalState>(SeasonalThemeNotifier.new);

/// The pack Home shows now: off when the learner turned themes off; the `?theme=`
/// preview when set; else the pack whose window contains now.
final activeSeasonProvider = Provider<SeasonalPack?>((ref) {
  if (!ref.watch(seasonalPrefsProvider.select((p) => p.themes))) return null;
  final s = ref.watch(seasonalThemeProvider);
  final now = ref.watch(seasonalClockProvider)();
  final preview = ref.watch(seasonalPreviewProvider);
  if (preview != null) {
    if (preview == 'none') return null;
    final listed = s.packs.where((p) => p.id == preview).firstOrNull;
    return listed?.copyWith(startsAt: now.subtract(const Duration(days: 1)), endsAt: now.add(const Duration(days: 1)), forced: true) ??
        SeasonalCatalog.preview(preview, now);
  }
  return resolveSeasonalPack(s.packs, now);
});

/// Whether the active pack's light effect may play: the pack has one, the server
/// allows it and the learner did not turn effects off. Screens also check
/// [MediaQuery.disableAnimationsOf] (reduce motion).
final seasonalEffectsOnProvider = Provider<bool>((ref) {
  final pack = ref.watch(activeSeasonProvider);
  return pack != null && pack.effect != SeasonalEffect.none && pack.effectsAllowed && ref.watch(seasonalPrefsProvider.select((p) => p.effects));
});
