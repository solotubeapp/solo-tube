import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/learning.dart';
import 'providers.dart';

/// What counts toward the daily streak. A day is active once the learner watched a
/// minute of video, reviewed one flashcard or wrote one dictation sentence, in their
/// own local day.
enum ActivityKind { watch, review, dictation }

/// The current time; overridden in tests.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// YYYY-MM-DD of [t]'s calendar date as it reads (local for local times).
String dayKey(DateTime t) => '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

/// The learner's date at the UTC instant [utc] for a UTC offset in minutes.
String dayKeyAt(DateTime utc, int offsetMinutes) => dayKey(utc.toUtc().add(Duration(minutes: offsetMinutes)));

DateTime _dateOf(String key) => DateTime.utc(int.parse(key.substring(0, 4)), int.parse(key.substring(5, 7)), int.parse(key.substring(8, 10)));

/// Current and best runs of consecutive active days. The current run ends today, or
/// yesterday while today has no activity yet (it is still alive until the day ends).
/// Mirrors store.ComputeStreak on the server.
({int current, int best, bool todayActive}) computeStreak(Iterable<String> days, String today) {
  final t = _dateOf(today).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
  final nums = {for (final d in days) _dateOf(d).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay}.where((n) => n <= t).toList()..sort();
  var run = 0, best = 0;
  int? prev;
  for (final n in nums) {
    run = prev != null && n == prev + 1 ? run + 1 : 1;
    prev = n;
    if (run > best) best = run;
  }
  final current = prev != null && (prev == t || prev == t - 1) ? run : 0;
  return (current: current, best: best, todayActive: prev == t);
}

class StreakState {
  const StreakState({required this.days, this.serverBest = 0, this.watchSec = const {}});
  final Set<String> days; // active days, YYYY-MM-DD in the learner's time zone
  final int serverBest;

  /// Seconds of video watched on this device per local day (the last two months), for
  /// the Profile "Minutes watched" chart.
  final Map<String, int> watchSec;

  ({int current, int best, bool todayActive}) at(DateTime now) {
    final s = computeStreak(days, dayKey(now));
    return (current: s.current, best: s.best > serverBest ? s.best : serverBest, todayActive: s.todayActive);
  }

  /// Active days in [year]/[month] up to and including [now]'s day.
  int activeDaysInMonth(int year, int month) {
    final prefix = '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-';
    return days.where((d) => d.startsWith(prefix)).length;
  }
}

/// Streak days are kept on the device and synced (idempotent daily totals); the
/// server computes the same streak from the learner's time zone offset. Other
/// features report activity with [recordActivity].
class StreakNotifier extends Notifier<StreakState> {
  static const _keepTotalsDays = 62;

  Map<String, ActivityTotals> _totals = {};
  Set<String> _pending = {};

  /// Unsent activity of accounts that signed out on this device, by uid (sent when
  /// the account signs in here again).
  Map<String, Map<String, ActivityTotals>> _parked = {};
  String? _owner;
  bool _ownerGuest = true;
  Future<void>? _running, _queued;

  @override
  StreakState build() {
    final j = ref.read(localStoreProvider).streak ?? const {};
    _totals = {for (final e in ((j['totals'] as Map?) ?? const {}).entries) e.key as String: ActivityTotals.fromJson(e.value as List)};
    _pending = {for (final d in (j['pending'] as List? ?? const [])) '$d'};
    _owner = j['owner'] as String?;
    _ownerGuest = j['owner_guest'] as bool? ?? true;
    _parked = {
      for (final e in ((j['parked'] as Map?) ?? const {}).entries)
        '${e.key}': {for (final d in (e.value as Map).entries) '${d.key}': ActivityTotals.fromJson(d.value as List)},
    };
    ref.listen(authStateProvider, (_, _) => unawaited(sync()));
    Future.microtask(() => ref.mounted ? sync() : null);
    return StreakState(days: {for (final d in (j['days'] as List? ?? const [])) '$d'}, serverBest: (j['best'] as num?)?.toInt() ?? 0, watchSec: _watchSec());
  }

  DateTime _now() => ref.read(clockProvider)();

  Map<String, int> _watchSec() => Map.unmodifiable({
    for (final e in _totals.entries)
      if (e.value.watchSec > 0) e.key: e.value.watchSec,
  });

  Future<void> _persist() => ref.read(localStoreProvider).setStreak({
    'days': state.days.toList()..sort(),
    'totals': {for (final e in _totals.entries) e.key: e.value.toJson()},
    'pending': _pending.toList(),
    'best': state.serverBest,
    'owner': _owner,
    'owner_guest': _ownerGuest,
    if (_parked.isNotEmpty)
      'parked': {
        for (final e in _parked.entries) e.key: {for (final d in e.value.entries) d.key: d.value.toJson()},
      },
  });

  /// Reports learning activity: [seconds] of video for [ActivityKind.watch], otherwise
  /// [count] flashcards reviewed or dictation sentences done.
  Future<void> recordActivity(ActivityKind kind, {double seconds = 0, int count = 1}) async {
    if (kind == ActivityKind.watch && seconds <= 0) return;
    final today = dayKey(_now());
    final before = _totals[today] ?? const ActivityTotals();
    final after = switch (kind) {
      ActivityKind.watch => before.add(watchSec: seconds.round().clamp(0, 600)),
      ActivityKind.review => before.add(reviews: count),
      ActivityKind.dictation => before.add(dictation: count),
    };
    _totals[today] = after;
    final cutoff = dayKey(_now().subtract(const Duration(days: _keepTotalsDays)));
    _totals.removeWhere((k, _) => k.compareTo(cutoff) < 0);
    final becameActive = after.active && !state.days.contains(today);
    if (becameActive) _pending.add(today);
    if (becameActive || kind == ActivityKind.watch) {
      state = StreakState(days: becameActive ? {...state.days, today} : state.days, serverBest: state.serverBest, watchSec: _watchSec());
    }
    await _persist();
    // Only a newly active day changes the streak, so only that is worth a request.
    if (becameActive) unawaited(sync());
  }

  /// Sends the pending days and adopts the server's view (union of days).
  Future<void> sync() {
    if (!ref.read(repositoryProvider).syncsLearnerState) return Future.value();
    final running = _running;
    if (running != null) {
      // A pass is in flight and may have missed the latest change: one more pass
      // after it, shared by every caller that asks meanwhile.
      return _queued ??= running.then((_) {
        _queued = null;
        return ref.mounted ? sync() : null;
      });
    }
    return _running = _sync().whenComplete(() => _running = null);
  }

  Future<void> _sync() async {
    final repo = ref.read(repositoryProvider);
    try {
      final auth = ref.read(authServiceProvider).current;
      if (auth.uid == null) return;
      if (_owner != auth.uid) {
        // Another account on this device: a guest's days move with them (the server
        // merges them too); a signed-out account's days stay with that account, and
        // the ones it had not sent yet are kept for it until it signs in here again.
        final previous = _owner;
        if (previous != null && !_ownerGuest) {
          final unsent = {
            ...?_parked[previous],
            for (final d in _pending)
              if (_totals[d] != null) d: _totals[d]!,
          };
          if (unsent.isNotEmpty) _parked[previous] = unsent;
          _totals = {};
          _pending = {};
          state = const StreakState(days: {});
        } else {
          _pending.addAll(_totals.entries.where((e) => e.value.active).map((e) => e.key));
        }
        final back = _parked.remove(auth.uid);
        if (back != null) {
          for (final e in back.entries) {
            _totals[e.key] = _max(_totals[e.key], e.value);
            _pending.add(e.key);
          }
          state = StreakState(
            days: {...state.days, ...back.entries.where((e) => e.value.active).map((e) => e.key)},
            serverBest: state.serverBest,
            watchSec: _watchSec(),
          );
        }
        _owner = auth.uid;
        _ownerGuest = !auth.signedIn;
        await _persist();
      }
      _ownerGuest = !auth.signedIn;
      final now = _now();
      final earliest = dayKey(now.subtract(const Duration(days: 60)));
      final sending = {
        for (final d in _pending)
          if (d.compareTo(earliest) >= 0 && _totals[d] != null) d: _totals[d]!,
      };
      final snap = await repo.postActivity(now.timeZoneOffset.inMinutes, sending);
      if (!ref.mounted) return;
      _pending.removeAll(_pending.where((d) => sending.containsKey(d) || d.compareTo(earliest) < 0).toList());
      state = StreakState(
        days: {...state.days, ...snap.days},
        serverBest: snap.best > state.serverBest ? snap.best : state.serverBest,
        watchSec: state.watchSec,
      );
      await _persist();
    } catch (_) {
      // Offline: pending days are kept and sent next time.
    }
  }
}

/// Field-wise maximum (daily totals only grow; the server keeps maxima too).
ActivityTotals _max(ActivityTotals? a, ActivityTotals b) => a == null
    ? b
    : ActivityTotals(
        watchSec: a.watchSec > b.watchSec ? a.watchSec : b.watchSec,
        reviews: a.reviews > b.reviews ? a.reviews : b.reviews,
        dictation: a.dictation > b.dictation ? a.dictation : b.dictation,
      );

final streakProvider = NotifierProvider<StreakNotifier, StreakState>(StreakNotifier.new);
