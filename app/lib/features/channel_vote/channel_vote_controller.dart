import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/community_repository.dart';
import '../../models/community_models.dart';

/// Profile > Channel vote (wave 3): the board, votes (applied at once, rolled back if
/// the server refuses) and suggestions.
class ChannelVoteState {
  const ChannelVoteState({this.board, this.loading = false, this.error, this.inFlight = const {}});
  final ChannelVoteBoard? board;
  final bool loading;
  final Object? error;

  /// Suggestions whose vote is being sent.
  final Set<int> inFlight;

  ChannelVoteState copyWith({ChannelVoteBoard? board, bool? loading, Object? error, bool clearError = false, Set<int>? inFlight}) => ChannelVoteState(
    board: board ?? this.board,
    loading: loading ?? this.loading,
    error: clearError ? null : error ?? this.error,
    inFlight: inFlight ?? this.inFlight,
  );
}

/// What happened to a suggestion, ready to show under the field.
class SuggestOutcome {
  const SuggestOutcome(this.message, {this.ok = false, this.code = ''});
  final String message;
  final bool ok;
  final String code;
}

class ChannelVoteController extends Notifier<ChannelVoteState> {
  @override
  ChannelVoteState build() {
    Future.microtask(load);
    return const ChannelVoteState(loading: true);
  }

  CommunityRepository? get _repo => ref.read(communityRepositoryProvider);

  Future<void> load() async {
    final repo = _repo;
    if (repo == null) return;
    state = state.copyWith(loading: true, clearError: true);
    try {
      state = state.copyWith(board: await repo.channelVote(), loading: false);
    } catch (e) {
      state = state.copyWith(loading: false, error: e);
    }
  }

  void _apply(int id, {required bool voted, int? votes, int? votesLeft}) {
    final b = state.board;
    if (b == null) return;
    var total = b.totalVotes;
    final cands = <ChannelSuggestion>[];
    for (final c in b.candidates) {
      if (c.id != id) {
        cands.add(c);
        continue;
      }
      final n = votes ?? math.max(0, c.votes + (voted ? 1 : -1));
      total += n - c.votes;
      cands.add(c.withVote(votes: n, voted: voted));
    }
    state = state.copyWith(
      board: b.copyWith(candidates: cands, totalVotes: total, votesLeft: votesLeft ?? (b.votesLeft + (voted ? -1 : 1)).clamp(0, b.weeklyLimit)),
    );
  }

  /// Votes for [c], or takes the vote back. Returns a message to show when it did not
  /// work (null on success).
  Future<String?> toggle(ChannelSuggestion c) async {
    final repo = _repo;
    final b = state.board;
    if (repo == null || b == null || state.inFlight.contains(c.id)) return null;
    final vote = !c.voted;
    if (vote && b.votesLeft <= 0) return 'You’ve used your ${b.weeklyLimit} votes this week. Take one back to vote for another channel.';
    state = state.copyWith(inFlight: {...state.inFlight, c.id});
    _apply(c.id, voted: vote); // at once; the server's numbers follow
    try {
      final r = await repo.voteChannel(c.id, vote);
      _apply(c.id, voted: vote, votes: r.votes, votesLeft: r.votesLeft);
      return null;
    } on ChannelVoteException catch (e) {
      _apply(c.id, voted: !vote);
      if (e.code == 'closed') await load();
      return e.message;
    } catch (_) {
      _apply(c.id, voted: !vote);
      return 'Couldn’t send your vote. Check your connection and try again.';
    } finally {
      state = state.copyWith(inFlight: {...state.inFlight}..remove(c.id));
    }
  }

  /// Suggests a channel.
  Future<SuggestOutcome> suggest(String input) async {
    final repo = _repo;
    if (repo == null) return const SuggestOutcome('Suggestions are not available right now.');
    if (input.trim().isEmpty) return const SuggestOutcome('Paste a YouTube channel link, like youtube.com/@channel.', code: 'empty');
    try {
      final r = await repo.suggestChannel(input.trim());
      final s = r.suggestion;
      await load();
      if (r.existing && s.isOpen) return SuggestOutcome('${s.label} is already in this week’s vote. Give it your vote!', ok: true, code: 'existing');
      if (s.isPending) return SuggestOutcome('Thanks! We’ll check ${s.label} and add it to the vote.', ok: true, code: 'pending');
      return SuggestOutcome('Thanks! ${s.label} is now in this week’s vote.', ok: true, code: 'open');
    } on ChannelVoteException catch (e) {
      return SuggestOutcome(e.message, code: e.code);
    } catch (_) {
      return const SuggestOutcome('Couldn’t send. Check your connection and try again.', code: 'network');
    }
  }
}

final channelVoteProvider = NotifierProvider.autoDispose<ChannelVoteController, ChannelVoteState>(ChannelVoteController.new);
