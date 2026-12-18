import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/streak.dart';
import '../../core/words.dart' show minuteClockProvider;
import '../../models/profile_models.dart';

/// Days shown by the Profile "Minutes watched" chart (today last).
const chartDays = 7;

/// The account's seconds watched per local day across devices, from the server (empty
/// without a backend or offline: the chart then shows this device's own totals).
/// Refetched when the identity changes and on pull-to-refresh.
final serverWatchTimeProvider = FutureProvider<WatchTime>((ref) async {
  ref.watch(authStateProvider.select((a) => a.value?.uid));
  final repo = ref.read(repositoryProvider);
  if (!repo.syncsLearnerState) return const {};
  final now = ref.read(clockProvider)();
  try {
    return await repo.watchTime(chartDays, now.timeZoneOffset.inMinutes);
  } catch (_) {
    return const {};
  }
});

/// One bar of the chart.
class DayWatch {
  const DayWatch({required this.day, required this.date, required this.seconds, required this.isToday});
  final String day; // YYYY-MM-DD
  final DateTime date;
  final int seconds;
  final bool isToday;
}

/// The last [chartDays] local days, oldest first: per day the larger of this device's
/// own total (streak activity, updated live while watching) and the account's
/// cross-device total from the server.
final weekWatchProvider = Provider<List<DayWatch>>((ref) {
  final local = ref.watch(streakProvider.select((s) => s.watchSec));
  final server = ref.watch(serverWatchTimeProvider).value ?? const {};
  final now = ref.watch(minuteClockProvider);
  final today = DateTime(now.year, now.month, now.day);
  return [
    for (var i = chartDays - 1; i >= 0; i--)
      () {
        final date = DateTime(today.year, today.month, today.day - i);
        final key = dayKey(date);
        final a = local[key] ?? 0, b = server[key] ?? 0;
        return DayWatch(day: key, date: date, seconds: a > b ? a : b, isToday: i == 0);
      }(),
  ];
});

/// "3h 12m", "45m", "0m".
String formatWatchTime(int seconds) {
  final m = (seconds / 60).floor();
  if (m < 60) return '${m}m';
  return m % 60 == 0 ? '${m ~/ 60}h' : '${m ~/ 60}h ${m % 60}m';
}

/// A paged list of the learner's own videos (watch history).
class VideoListState {
  const VideoListState({this.items = const [], this.cursor, this.loading = false, this.loadedOnce = false, this.error});
  final List<ListedVideo> items;
  final String? cursor;
  final bool loading, loadedOnce;
  final Object? error;
}

/// Profile > Watch history, most recent first, paged.
class WatchHistoryNotifier extends Notifier<VideoListState> {
  @override
  VideoListState build() {
    Future.microtask(refresh);
    return const VideoListState(loading: true);
  }

  Future<void> _load({required bool more}) async {
    if (more && (state.loading || state.cursor == null)) return;
    state = VideoListState(items: state.items, cursor: state.cursor, loading: true, loadedOnce: state.loadedOnce);
    try {
      final page = await ref.read(repositoryProvider).watchHistory(cursor: more ? state.cursor : null);
      if (!ref.mounted) return;
      final seen = more ? {for (final v in state.items) v.video.id} : <String>{};
      state = VideoListState(
        items: [if (more) ...state.items, ...page.items.where((v) => !seen.contains(v.video.id))],
        cursor: page.nextCursor,
        loadedOnce: true,
      );
    } catch (e) {
      if (!ref.mounted) return;
      state = VideoListState(items: state.items, cursor: state.cursor, loadedOnce: true, error: e);
    }
  }

  Future<void> refresh() => _load(more: false);
  Future<void> loadMore() => _load(more: true);
}

final watchHistoryProvider = NotifierProvider.autoDispose<WatchHistoryNotifier, VideoListState>(WatchHistoryNotifier.new);
