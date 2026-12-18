import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../data/repository.dart';
import '../../models/discover_models.dart';
import '../home/feed_controller.dart';
import '../notifications/notifications_controller.dart';

/// Follow and mute changes made in this session, layered over what the server said
/// (so every screen shows the same state right away).
class FollowState {
  const FollowState({this.following = const {}, this.muted = const {}});
  final Map<String, bool> following, muted;

  bool isFollowing(String channelId, {bool fallback = false}) => following[channelId] ?? fallback;
  bool isMuted(String channelId, {bool fallback = false}) => muted[channelId] ?? fallback;
}

/// The follow use-case: optimistic update and server write for our own Follow buttons,
/// plus the reaction to every follow saved anywhere in the app (the player's button
/// included, through [SoloRepository.followChanges]): feeds refresh and, on the first
/// follow, the notification pre-permission screen opens.
class FollowController extends Notifier<FollowState> {
  /// How the controller opens the pre-permission screen (set by the app to the router).
  void Function(String location)? open;

  String? _titleFor;
  String? _title;

  @override
  FollowState build() {
    final sub = ref.read(repositoryProvider).followChanges.listen((e) => _followChanged(e.$1, e.$2));
    ref.onDispose(sub.cancel);
    return const FollowState();
  }

  /// [title] personalises the pre-permission screen ("City Diaries posted a new video").
  Future<void> setFollow(String channelId, bool follow, {String? title}) async {
    final before = state;
    state = FollowState(following: {...state.following, channelId: follow}, muted: state.muted);
    HapticFeedback.selectionClick();
    _titleFor = channelId;
    _title = title;
    try {
      await ref.read(repositoryProvider).setFollow(channelId, follow);
    } catch (e) {
      state = before;
      rethrow;
    }
  }

  Future<void> _followChanged(String channelId, bool follow) async {
    if (state.following[channelId] != follow) {
      state = FollowState(following: {...state.following, channelId: follow}, muted: state.muted);
    }
    ref.invalidate(feedProvider(FeedTab.following));
    ref.invalidate(followedChannelsProvider);
    final title = _titleFor == channelId ? _title : null;
    _titleFor = _title = null;
    final o = open;
    if (!follow || o == null) return;
    await ref.read(notifPermissionFlowProvider).onFollowed((loc) => o(title == null ? loc : '$loc?channel=${Uri.encodeQueryComponent(title)}'));
  }

  /// Mutes or unmutes push alerts for a followed channel.
  Future<void> setMuted(String channelId, bool muted) async {
    final before = state;
    state = FollowState(following: state.following, muted: {...state.muted, channelId: muted});
    HapticFeedback.selectionClick();
    try {
      await ref.read(repositoryProvider).setChannelMuted(channelId, muted);
    } catch (e) {
      state = before;
      rethrow;
    }
  }
}

final followControllerProvider = NotifierProvider<FollowController, FollowState>(FollowController.new);

/// "Channels you follow" (Profile).
final followedChannelsProvider = FutureProvider.autoDispose<List<ChannelSummary>>((ref) => ref.read(repositoryProvider).followedChannels());
