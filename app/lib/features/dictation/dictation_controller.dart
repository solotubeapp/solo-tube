import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/entitlements.dart';
import '../../core/providers.dart';
import '../../models/explain_dictation.dart';
import 'checker.dart';
import 'dictation_items.dart';

/// The clock dictation days are counted with (tests override it).
final dictationClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// The learner's local calendar day, YYYY-MM-DD: the Free limit resets at local midnight.
String dictationDay(DateTime t) => '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

/// Whether a Free counter is shown: only when 20% or less is left (owner's rule; the
/// approved designs show "1 left" of 5).
bool showFreeCounter(int left, int limit) => limit > 0 && left * 5 <= limit;

/// Today's dictation count.
class DictationQuota {
  const DictationQuota({required this.day, required this.used, required this.premium});
  final String day;
  final int used;
  final bool premium;

  int get limit => FreeLimits.dictationPerDay;
  int get left => premium ? 1 << 30 : max(0, limit - used);
  bool get reached => !premium && used >= limit;

  /// Header text ("1 free sentence left today"), or null when it is not shown.
  String? get counterText {
    if (premium || !showFreeCounter(left, limit)) return null;
    if (left == 0) return 'No free sentences left today';
    return '$left free sentence${left == 1 ? '' : 's'} left today';
  }
}

/// Counts finished sentences on the device first (offline, static preview) and
/// mirrors them to the server, which keeps the count across devices. A completion
/// that could not be sent is kept and resent later; the server ignores repeats.
class DictationQuotaNotifier extends Notifier<DictationQuota> {
  static const _recentMax = 300;
  bool _serverPremium = false;

  @override
  DictationQuota build() {
    final premium = ref.watch(entitlementProvider).isPremium;
    final s = _state;
    final today = _today;
    final used = s['day'] == today ? (s['used'] as num? ?? 0).toInt() : 0;
    return DictationQuota(day: today, used: used, premium: premium || _serverPremium);
  }

  String get _today => dictationDay(ref.read(dictationClockProvider)());
  Map<String, Object?> get _state => ref.read(localStoreProvider).dictationState;

  /// Keys (videoId:cue) of sentences done recently, newest last.
  Set<String> get recentKeys => {for (final k in (_state['recent'] as List? ?? const [])) '$k'};

  Future<void> _save(Map<String, Object?> s) => ref.read(localStoreProvider).setDictationState(s);

  /// Catches up with the server (other devices) and resends pending completions.
  Future<void> refresh() async {
    _rollDay();
    await _flushPending();
    try {
      final d = await ref.read(repositoryProvider).dictationToday(_today);
      if (ref.mounted) _adopt(d);
    } catch (_) {
      // Offline: the device count stands.
    }
  }

  void _rollDay() {
    if (state.day != _today) state = build();
  }

  void _adopt(DictationDay d) {
    if (d.day != _today) return;
    _serverPremium = d.premium;
    final used = max(state.used, d.used);
    if (used != state.used) {
      final s = _state;
      unawaited(_save({...s, 'day': _today, 'used': used, 'keys': s['day'] == _today ? s['keys'] : const <String>[]}));
    }
    state = DictationQuota(day: _today, used: used, premium: state.premium || d.premium);
  }

  /// Records a finished (checked) sentence. Returns false when it was already counted today.
  Future<bool> complete(DictationItem item, DictationResult r) async {
    _rollDay();
    final s = _state;
    final today = _today;
    final keys = s['day'] == today ? [for (final k in (s['keys'] as List? ?? const [])) '$k'] : <String>[];
    final recent = [for (final k in (s['recent'] as List? ?? const [])) '$k'];
    final pending = [for (final p in (s['pending'] as List? ?? const [])) (p as Map).cast<String, Object?>()];
    final fresh = !keys.contains(item.key);
    if (fresh) keys.add(item.key);
    recent
      ..remove(item.key)
      ..add(item.key);
    if (recent.length > _recentMax) recent.removeRange(0, recent.length - _recentMax);
    if (fresh) pending.add({'day': today, 'key': item.key, 'correct': r.right, 'total': r.total});
    final used = fresh ? state.used + 1 : state.used;
    await _save({'day': today, 'used': used, 'keys': keys, 'recent': recent, 'pending': pending});
    if (!ref.mounted) return fresh;
    state = DictationQuota(day: today, used: used, premium: state.premium);
    unawaited(_flushPending());
    return fresh;
  }

  bool _flushing = false;

  Future<void> _flushPending() async {
    if (_flushing) return;
    _flushing = true;
    try {
      final repo = ref.read(repositoryProvider);
      while (ref.mounted) {
        final s = _state;
        final pending = [for (final p in (s['pending'] as List? ?? const [])) (p as Map).cast<String, Object?>()];
        if (pending.isEmpty) return;
        final p = pending.first;
        try {
          final d = await repo.dictationDone('${p['day']}', '${p['key']}', (p['correct'] as num? ?? 0).toInt(), (p['total'] as num? ?? 0).toInt());
          if (ref.mounted) _adopt(d);
        } on DictationLimitException catch (e) {
          if (ref.mounted) _adopt(e.day); // another device used today's sentences: the server's count wins
        } on DioException catch (e) {
          final code = e.response?.statusCode ?? 0;
          // 4xx: the server will never take it (e.g. a day long past); drop it.
          if (code < 400 || code >= 500) return; // offline / server trouble: keep it for later
        } catch (_) {
          return;
        }
        final now = _state;
        final rest = [for (final q in (now['pending'] as List? ?? const [])) (q as Map).cast<String, Object?>()]
          ..removeWhere((q) => q['key'] == p['key'] && q['day'] == p['day']);
        await _save({...now, 'pending': rest});
      }
    } finally {
      _flushing = false;
    }
  }
}

final dictationQuotaProvider = NotifierProvider<DictationQuotaNotifier, DictationQuota>(DictationQuotaNotifier.new);
