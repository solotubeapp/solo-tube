import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import 'providers.dart';

/// Behaviour events for recommendations (impressions, plays, taps...). Batched and
/// dropped silently when offline so the UI never waits on analytics. A failed batch
/// is resent unchanged with the same batch id, which the server deduplicates.
class EventLogger {
  EventLogger(this._ref) {
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => flush());
  }

  final Ref _ref;
  final _queue = <Map<String, Object?>>[];
  final _session = const Uuid().v7();
  Timer? _timer;
  bool _sending = false;
  // The batch in flight (or waiting to be retried) and its id.
  List<Map<String, Object?>>? _pending;
  String? _pendingId;

  void log(
    String type, {
    String? videoId,
    String? channelId,
    String? surface,
    int? rank,
    String? requestId,
    double? positionSec,
    Map<String, Object?>? props,
  }) {
    _queue.add({
      'event_id': const Uuid().v7(),
      'session_id': _session,
      'type': type,
      'video_id': ?videoId,
      'channel_id': ?channelId,
      'surface': ?surface,
      'rank': ?rank,
      'request_id': ?requestId,
      'position_sec': ?positionSec,
      'client_ts': DateTime.now().toUtc().toIso8601String(),
      'props': ?props,
    });
    if (_queue.length >= 30) unawaited(flush());
  }

  Future<void> flush() async {
    if (_sending || (_pending == null && _queue.isEmpty)) return;
    _sending = true;
    if (_pending == null) {
      final n = _queue.length < 200 ? _queue.length : 200;
      _pending = _queue.sublist(0, n);
      _pendingId = const Uuid().v7();
      _queue.removeRange(0, n);
    }
    try {
      await _ref.read(repositoryProvider).sendEvents(_pendingId!, _pending!);
      _pending = null;
      _pendingId = null;
    } catch (_) {
      if (_queue.length > 1000) _queue.removeRange(0, _queue.length - 1000); // bound memory when offline
    } finally {
      _sending = false;
    }
  }

  void dispose() => _timer?.cancel();
}

final eventsProvider = Provider<EventLogger>((ref) {
  final l = EventLogger(ref);
  ref.onDispose(l.dispose);
  return l;
});
