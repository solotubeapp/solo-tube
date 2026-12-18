import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/models.dart';

/// Small on-device state: onboarding answers, player settings, saved words and,
/// in static (no backend) mode, progress and follows.
class LocalStore {
  LocalStore(this._p);
  final SharedPreferences _p;

  static Future<LocalStore> open() async => LocalStore(await SharedPreferences.getInstance());

  // Onboarding / profile -----------------------------------------------------
  bool get onboarded => _p.getBool('onboarded') ?? false;
  Future<void> setOnboarded(bool v) => _p.setBool('onboarded', v);
  String get nativeLang => _p.getString('native_lang') ?? 'vi';
  Future<void> setNativeLang(String v) => _p.setString('native_lang', v);
  double get level => _p.getDouble('level') ?? 5;
  Future<void> setLevel(double v) => _p.setDouble('level', v);
  List<int> get topics => [for (final s in _p.getStringList('topics') ?? const <String>[]) int.parse(s)];
  Future<void> setTopics(List<int> v) => _p.setStringList('topics', [for (final t in v) '$t']);
  String? get guestId => _p.getString('guest_id');
  Future<void> setGuestId(String v) => _p.setString('guest_id', v);

  // Player settings ----------------------------------------------------------
  Map<String, Object?> get settings {
    final raw = _p.getString('settings');
    return raw == null ? {} : (jsonDecode(raw) as Map).cast<String, Object?>();
  }

  Future<void> mergeSettings(Map<String, Object?> patch) => _p.setString('settings', jsonEncode({...settings, ...patch}));

  // Saved words --------------------------------------------------------------
  List<SavedWord> get savedWords {
    final raw = _p.getString('saved_words');
    if (raw == null) return [];
    return [for (final j in jsonDecode(raw) as List) SavedWord.fromJson((j as Map).cast<String, dynamic>())];
  }

  Future<void> setSavedWords(List<SavedWord> v) => _p.setString('saved_words', jsonEncode([for (final w in v) w.toJson()]));

  // Static-mode progress & follows -------------------------------------------
  Map<String, List<num>> get progress {
    final raw = _p.getString('progress');
    if (raw == null) return {};
    return (jsonDecode(raw) as Map).map((k, v) => MapEntry(k as String, (v as List).cast<num>()));
  }

  /// position, duration, updatedAt(ms) per video.
  Future<void> saveProgress(String id, double pos, int dur) {
    final p = progress..[id] = [pos, dur, DateTime.now().millisecondsSinceEpoch];
    return _p.setString('progress', jsonEncode(p));
  }

  Set<String> get follows => (_p.getStringList('follows') ?? const <String>[]).toSet();
  Future<void> setFollows(Set<String> v) => _p.setStringList('follows', v.toList());

  // A guest -> account merge that could not reach the server yet. The guest's Firebase
  // token is only valid for about an hour, so it is retried on the next launches
  // within that window.
  (String token, DateTime at)? get pendingMerge {
    final t = _p.getString('pending_merge_token');
    final at = _p.getInt('pending_merge_at');
    return t == null || at == null ? null : (t, DateTime.fromMillisecondsSinceEpoch(at));
  }

  Future<void> setPendingMerge(String? token) async {
    if (token == null) {
      await _p.remove('pending_merge_token');
      await _p.remove('pending_merge_at');
    } else {
      await _p.setString('pending_merge_token', token);
      await _p.setInt('pending_merge_at', DateTime.now().millisecondsSinceEpoch);
    }
  }

  // Search & notifications (wave 2) -----------------------------------------
  /// Stable id of this app install (push tokens are stored per install).
  String get deviceId {
    final id = _p.getString('device_id');
    if (id != null) return id;
    final fresh = const Uuid().v4();
    _p.setString('device_id', fresh);
    return fresh;
  }

  List<String> get recentSearches => _p.getStringList('recent_searches') ?? const [];
  Future<void> setRecentSearches(List<String> v) => _p.setStringList('recent_searches', v);

  /// The pre-permission screen was shown (it is offered once, on the first follow).
  bool get notifPermissionAsked => _p.getBool('notif_permission_asked') ?? false;
  Future<void> setNotifPermissionAsked(bool v) => _p.setBool('notif_permission_asked', v);

  Map<String, Object?>? get notificationSettings {
    final raw = _p.getString('notification_settings');
    return raw == null ? null : (jsonDecode(raw) as Map).cast<String, Object?>();
  }

  Future<void> setNotificationSettings(Map<String, Object?> v) => _p.setString('notification_settings', jsonEncode(v));

  // Static mode: per-channel mute and which derived notifications were read.
  Set<String> get mutedChannels => (_p.getStringList('muted_channels') ?? const <String>[]).toSet();
  Future<void> setMutedChannels(Set<String> v) => _p.setStringList('muted_channels', v.toList());
  Set<String> get readNotifications => (_p.getStringList('read_notifications') ?? const <String>[]).toSet();
  Future<void> setReadNotifications(Set<String> v) => _p.setStringList('read_notifications', v.toList());

  Future<void> clearAll() => _p.clear();
}
