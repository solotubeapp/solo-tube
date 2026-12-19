import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'config.dart';
import 'platform/online_events.dart';

/// Connectivity (wave 3, design Offline). The app learns it lost the network from
/// failed requests (and, on the web, the browser's offline event); while offline it
/// probes the server with backoff and on "Try again", and flips back on the first
/// answer. Cached content (loaded feeds, saved words, flashcards) stays usable.

/// Whether [e] means the device could not reach the server at all (as opposed to an
/// HTTP error from a reachable server).
bool isNetworkError(Object? e) {
  if (e is! DioException) return false;
  return switch (e.type) {
    DioExceptionType.connectionError || DioExceptionType.connectionTimeout || DioExceptionType.sendTimeout || DioExceptionType.receiveTimeout => true,
    DioExceptionType.unknown => e.response == null && '${e.error}'.contains(RegExp('Socket|XMLHttpRequest|Network|Failed host lookup', caseSensitive: false)),
    _ => false,
  };
}

@immutable
class NetworkStatus {
  const NetworkStatus({this.online = true, this.checking = false});
  final bool online;

  /// A "Try again" probe is running.
  final bool checking;
}

/// The client of [networkProbeProvider]: short timeouts, every status is an answer.
final networkProbeDioProvider = Provider<Dio>(
  (ref) => Dio(BaseOptions(connectTimeout: const Duration(seconds: 5), receiveTimeout: const Duration(seconds: 5), validateStatus: (_) => true)),
);

/// Asks the server whether it can be reached (any HTTP answer counts).
final networkProbeProvider = Provider<Future<bool> Function()>((ref) {
  final dio = ref.watch(networkProbeDioProvider);
  final url = AppConfig.isStatic ? '${AppConfig.staticBase}/theme.json' : '${AppConfig.apiBase}/healthz';
  return () async {
    try {
      await dio.get<dynamic>(
        url,
        options: Options(responseType: ResponseType.plain, headers: {'Cache-Control': 'no-cache'}),
      );
      return true;
    } catch (_) {
      return false;
    }
  };
});

class NetworkStatusNotifier extends Notifier<NetworkStatus> {
  Timer? _probe;
  int _attempt = 0;

  /// Delays between background probes while offline.
  static const backoff = [Duration(seconds: 5), Duration(seconds: 10), Duration(seconds: 20), Duration(seconds: 40), Duration(seconds: 60)];

  @override
  NetworkStatus build() {
    final sub = browserOnlineChanges()?.listen((on) => on ? retry() : _goOffline());
    ref.onDispose(() {
      sub?.cancel();
      _probe?.cancel();
    });
    final on = browserOnline() ?? true;
    if (!on) Future.microtask(_scheduleProbe);
    return NetworkStatus(online: on);
  }

  /// A request failed: when it could not reach the server, the app is offline.
  void report(Object? error) {
    if (isNetworkError(error)) _goOffline();
  }

  /// A request succeeded: the app is online.
  void reportOk() {
    if (state.online) return;
    _probe?.cancel();
    _attempt = 0;
    state = const NetworkStatus();
  }

  void _goOffline() {
    if (!state.online) return;
    state = const NetworkStatus(online: false);
    _attempt = 0;
    _scheduleProbe();
  }

  void _scheduleProbe() {
    _probe?.cancel();
    if (state.online) return;
    final wait = backoff[_attempt.clamp(0, backoff.length - 1)];
    _attempt++;
    _probe = Timer(wait, () async {
      if (await ref.read(networkProbeProvider)()) {
        reportOk();
      } else {
        _scheduleProbe();
      }
    });
  }

  /// "Try again": probes now. Returns whether the server answered.
  Future<bool> retry() async {
    _probe?.cancel();
    state = NetworkStatus(online: state.online, checking: true);
    final ok = await ref.read(networkProbeProvider)();
    if (ok) {
      _attempt = 0;
      state = const NetworkStatus();
    } else {
      state = const NetworkStatus(online: false);
      _scheduleProbe();
    }
    return ok;
  }
}

final networkStatusProvider = NotifierProvider<NetworkStatusNotifier, NetworkStatus>(NetworkStatusNotifier.new);
