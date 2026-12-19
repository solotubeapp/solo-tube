import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/config.dart';
import '../../core/providers.dart';
import '../../models/discover_models.dart';
import 'push_messaging.dart';
import '../../core/platform/app_platform.dart';

// ---------------------------------------------------------------- inbox

class InboxState {
  const InboxState({this.items = const [], this.cursor, this.loading = false, this.loadedOnce = false, this.error});
  final List<InboxItem> items;
  final String? cursor;
  final bool loading, loadedOnce;
  final Object? error;
  bool get hasMore => cursor != null;
}

/// The Notifications screen list.
class InboxNotifier extends Notifier<InboxState> {
  @override
  InboxState build() {
    Future.microtask(refresh);
    return const InboxState(loading: true);
  }

  Future<void> refresh() async {
    state = InboxState(items: state.items, loading: true, loadedOnce: state.loadedOnce);
    try {
      final page = await ref.read(repositoryProvider).notifications();
      state = InboxState(items: page.items, cursor: page.nextCursor, loadedOnce: true);
      ref.read(unreadCountProvider.notifier).set(page.unreadCount);
    } catch (e) {
      state = InboxState(items: state.items, loadedOnce: true, error: e);
    }
  }

  Future<void> loadMore() async {
    if (state.loading || !state.hasMore) return;
    state = InboxState(items: state.items, cursor: state.cursor, loading: true, loadedOnce: true);
    try {
      final page = await ref.read(repositoryProvider).notifications(cursor: state.cursor);
      final seen = {for (final i in state.items) i.id};
      state = InboxState(items: [...state.items, ...page.items.where((i) => !seen.contains(i.id))], cursor: page.nextCursor, loadedOnce: true);
    } catch (e) {
      state = InboxState(items: state.items, cursor: state.cursor, loadedOnce: true, error: e);
    }
  }

  /// Opening the screen reads everything: the unread dots stay visible for this visit
  /// (the list keeps its state) and the bell badge clears.
  Future<void> markAllRead() async {
    if (ref.read(unreadCountProvider) == 0 && state.items.every((i) => i.read)) return;
    ref.read(unreadCountProvider.notifier).set(0);
    try {
      await ref.read(repositoryProvider).markNotificationsRead(all: true);
    } catch (_) {
      // Offline: the badge comes back on the next refresh, nothing is lost.
    }
  }
}

final inboxProvider = NotifierProvider<InboxNotifier, InboxState>(InboxNotifier.new);

/// Unread notifications (the bell badge on Home).
class UnreadCountNotifier extends Notifier<int> {
  @override
  int build() {
    // New videos may have arrived while the app was in the background.
    final lifecycle = AppLifecycleListener(onResume: refresh);
    ref.onDispose(lifecycle.dispose);
    Future.microtask(refresh);
    return 0;
  }

  void set(int n) => state = n;

  Future<void> refresh() async {
    try {
      final n = await ref.read(repositoryProvider).unreadNotifications();
      if (ref.mounted) state = n;
    } catch (_) {
      // The badge keeps its last value; it is refreshed on the next resume or push.
    }
  }
}

final unreadCountProvider = NotifierProvider<UnreadCountNotifier, int>(UnreadCountNotifier.new);

// ---------------------------------------------------------------- settings

/// Push settings: saved on the device first (the toggle reacts at once), then sent to
/// the server, which applies them when it delivers. They belong to one account: after a
/// sign-out or a switch to another account the next identity's settings are loaded,
/// never the previous account's sent in its name (a guest's unsent change follows the
/// guest into the account it signs in to, like saved words do).
class NotificationSettingsNotifier extends Notifier<NotificationSettings> {
  String? _owner;
  bool _ownerGuest = true;

  /// A change the server has not confirmed yet.
  bool _dirty = false;

  /// The state is this account's (loaded from the server or changed here).
  bool _known = false;
  Future<void>? _running, _queued;

  @override
  NotificationSettings build() {
    final j = ref.read(localStoreProvider).notificationSettingsSync;
    var s = const NotificationSettings();
    if (j != null) {
      _owner = j['owner'] as String?;
      _ownerGuest = j['owner_guest'] as bool? ?? true;
      _dirty = j['dirty'] == true;
      final m = j['settings'];
      if (m is Map) {
        s = NotificationSettings.fromJson(m.cast<String, dynamic>());
        _known = true;
      }
    }
    ref.listen(authStateProvider, (_, _) => unawaited(sync()));
    Future.microtask(() => ref.mounted ? sync() : null);
    return s;
  }

  Future<void> _persist() => ref.read(localStoreProvider).setNotificationSettingsSync({
    'owner': _owner,
    'owner_guest': _ownerGuest,
    'dirty': _dirty,
    if (_known) 'settings': state.toJson(),
  });

  /// Sends an unconfirmed change, or loads the account's settings when the device does
  /// not have them. Overlapping calls coalesce; failures are retried on the next call.
  Future<void> sync() {
    final running = _running;
    if (running != null) {
      return _queued ??= running.then((_) {
        _queued = null;
        return ref.mounted ? sync() : null;
      });
    }
    return _running = _sync().whenComplete(() => _running = null);
  }

  Future<void> _sync() async {
    final auth = ref.read(authServiceProvider).current;
    final uid = auth.uid;
    if (uid == null) return;
    if (_owner != uid) _switchOwner(uid);
    _ownerGuest = !auth.signedIn;
    await _persist();
    if (!ref.mounted) return;
    final repo = ref.read(repositoryProvider);
    try {
      if (_dirty) {
        final sent = state;
        await repo.updateNotificationSettings(sent);
        // A newer change (or another account) since: that one is sent by the next pass.
        if (!ref.mounted || _owner != uid || !identical(state, sent)) return;
        _dirty = false;
      } else if (!_known) {
        final s = await repo.notificationSettings();
        if (!ref.mounted || _owner != uid || _dirty || _known) return;
        state = s;
        _known = true;
      } else {
        return;
      }
      if (ref.mounted) await _persist();
    } catch (_) {
      // Offline or server error: retried on the next launch, sign-in or change.
    }
  }

  /// Another identity on this device.
  void _switchOwner(String uid) {
    final previous = _owner;
    _owner = uid;
    if (previous == null) return; // first identity on this install: the settings are its own
    if (_ownerGuest && _dirty) return; // a guest's unsent choice goes with it into the account
    state = const NotificationSettings();
    _dirty = false;
    _known = false;
  }

  Future<void> update(NotificationSettings s) async {
    state = s;
    _dirty = true;
    _known = true;
    await _persist();
    await sync();
  }

  /// The "New video alerts" switch. Turning it on asks for system permission if needed.
  Future<void> setEnabled(bool on) async {
    await update(state.copyWith(enabled: on));
    if (on) await ref.read(pushControllerProvider.notifier).requestAndRegister();
  }
}

final notificationSettingsProvider = NotifierProvider<NotificationSettingsNotifier, NotificationSettings>(NotificationSettingsNotifier.new);

// ---------------------------------------------------------------- push

/// Where a tapped push may lead (anything else is ignored).
String? routeFromPush(Map<String, String> data) {
  final r = data['route'];
  final watch = RegExp(r'^/watch/[A-Za-z0-9_-]{11}$');
  final channel = RegExp(r'^/channel/UC[A-Za-z0-9_-]{22}$');
  if (r != null && (watch.hasMatch(r) || channel.hasMatch(r) || r == '/notifications')) return r;
  final v = data['video_id'];
  if (v != null && RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(v)) return '/watch/$v';
  return null;
}

enum PushPermission { unknown, granted, denied, unsupported }

/// Registers this install's push token, keeps it fresh, opens tapped notifications and
/// updates the badge when a push arrives while the app is open.
class PushController extends Notifier<PushPermission> {
  final _subs = <StreamSubscription<Object?>>[];
  bool _started = false;

  /// Set by the app once the router exists (tapped notifications navigate with it).
  GoRouter? router;

  @override
  PushPermission build() {
    ref.onDispose(() {
      for (final s in _subs) {
        s.cancel();
      }
    });
    return ref.read(pushMessagingProvider).supported ? PushPermission.unknown : PushPermission.unsupported;
  }

  PushMessaging get _push => ref.read(pushMessagingProvider);

  /// Called once at app start.
  Future<void> start() async {
    if (_started || !_push.supported) return;
    _started = true;
    _subs
      ..add(_push.tokenRefresh.listen(_register))
      ..add(
        _push.foreground.listen((_) {
          ref.read(unreadCountProvider.notifier).refresh();
          if (ref.read(inboxProvider.exists)) ref.read(inboxProvider.notifier).refresh();
        }),
      )
      ..add(_push.opened.listen(_open));
    final initial = await _push.initialMessage();
    if (initial != null) _open(initial);
    if (await _push.hasPermission()) {
      state = PushPermission.granted;
      await _registerCurrent();
    }
  }

  void _open(Map<String, String> data) {
    final route = routeFromPush(data);
    if (route == null) return;
    ref.read(unreadCountProvider.notifier).refresh();
    router?.push(route);
  }

  /// Asks the system for permission (after our own pre-permission screen) and registers.
  Future<bool> requestAndRegister() async {
    if (!_push.supported) return false;
    final ok = await _push.requestPermission();
    state = ok ? PushPermission.granted : PushPermission.denied;
    if (ok) await _registerCurrent();
    return ok;
  }

  Future<void> _registerCurrent() async {
    try {
      final t = await _push.token();
      if (t != null) await _register(t);
    } catch (e) {
      debugPrint('push token: $e');
    }
  }

  Future<void> _register(String token) async {
    final local = ref.read(localStoreProvider);
    try {
      await ref
          .read(repositoryProvider)
          .registerPushToken(
            token,
            deviceId: local.deviceId,
            platform: defaultTargetPlatform.name,
            utcOffsetMin: DateTime.now().timeZoneOffset.inMinutes,
          );
    } catch (_) {
      // Registered again on the next start or token refresh.
    }
  }

  /// After sign-in the account changed: move this install's token to it, and show
  /// the new account's push settings (the settings notifier may not be listening while
  /// no screen shows it).
  Future<void> onAccountChanged() async {
    if (ref.read(notificationSettingsProvider.exists)) unawaited(ref.read(notificationSettingsProvider.notifier).sync());
    if (state == PushPermission.granted) await _registerCurrent();
  }
}

final pushControllerProvider = NotifierProvider<PushController, PushPermission>(PushController.new);

// ---------------------------------------------------------------- pre-permission

/// Offers our own pre-permission screen once, the first time the learner follows a
/// channel (system prompts can only be shown once, so we ask when it makes sense).
class NotifPermissionFlow {
  NotifPermissionFlow(this._ref);
  final Ref _ref;

  /// Opens the screen through [open] (the router) when it should be shown.
  Future<bool> onFollowed(void Function(String location) open) async {
    final local = _ref.read(localStoreProvider);
    if (local.notifPermissionAsked) return false;
    final push = _ref.read(pushMessagingProvider);
    if (push.supported && await push.hasPermission()) {
      await local.setNotifPermissionAsked(true);
      await _ref.read(pushControllerProvider.notifier).requestAndRegister();
      return false;
    }
    // Without push (web preview) the screen explains that alerts come with the app.
    if (!push.supported && !AppConfig.isStatic && !AppPlatform.isWeb) return false;
    await local.setNotifPermissionAsked(true);
    open('/notifications/permission');
    return true;
  }
}

final notifPermissionFlowProvider = Provider<NotifPermissionFlow>(NotifPermissionFlow.new);
