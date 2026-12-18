import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/entitlements.dart';
import '../../core/providers.dart';
import '../../core/streak.dart';
import '../../models/premium.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../profile/video_list_screens.dart' show ProfilePageHeader;

/// The account's Premium devices (GET /v1/me/devices). Loaded when a devices screen
/// opens; removing a device updates it from the server's answer.
class DevicesNotifier extends AsyncNotifier<DeviceList> {
  @override
  Future<DeviceList> build() {
    // The plan may have changed elsewhere (bought, expired, this device removed).
    unawaited(ref.read(entitlementProvider.notifier).refresh(minInterval: const Duration(seconds: 20)));
    return ref.read(repositoryProvider).devices();
  }

  Future<void> reload() async {
    state = await AsyncValue.guard(() => ref.read(repositoryProvider).devices());
  }

  /// Signs [deviceId] out of Premium. With [claim], this device takes its place.
  /// Throws [DeviceRemovalLimitException] after 3 removals in 30 days.
  Future<void> remove(String deviceId, {bool claim = false}) async {
    final list = await ref.read(repositoryProvider).removeDevice(deviceId, claim: claim);
    state = AsyncData(list);
    await ref.read(entitlementProvider.notifier).refresh();
  }

  /// Adopts a list the server sent with an error (409 device_limit).
  void show(DeviceList list) => state = AsyncData(list);

  /// Takes a free Premium slot for this device. Throws [DeviceLimitException] when
  /// all slots are taken.
  Future<void> claim() async {
    final e = await ref.read(repositoryProvider).claimDevice();
    await ref.read(entitlementProvider.notifier).apply(e);
    await reload();
  }
}

final devicesProvider = AsyncNotifierProvider.autoDispose<DevicesNotifier, DeviceList>(DevicesNotifier.new);

/// "Active now", "2 hours ago", "yesterday", "12 days ago".
String lastSeenLabel(DateTime seen, DateTime now) {
  final d = now.difference(seen);
  if (d.inMinutes < 5) return 'Active now';
  if (d.inMinutes < 60) return '${d.inMinutes} minutes ago';
  if (d.inHours < 24) return d.inHours == 1 ? '1 hour ago' : '${d.inHours} hours ago';
  if (d.inDays < 2) return 'yesterday';
  return '${d.inDays} days ago';
}

String _deviceLine(PremiumDevice d, DateTime now) {
  final seen = lastSeenLabel(d.lastSeen, now);
  return '${d.kind} · ${seen == 'Active now' ? seen : 'active $seen'}';
}

IconData _deviceIcon(PremiumDevice d) => switch (d.platform) {
  'web' => Icons.laptop_mac_rounded,
  'ios' || 'android' => Icons.smartphone_rounded,
  _ => Icons.devices_other_rounded,
};

const _rulesNote = 'Devices you don’t use for 60 days are removed automatically. You can sign out up to 3 devices every 30 days.';

/// Settings > Devices (design: Devices): the devices using the account's Premium,
/// with "This device" and Sign out for the others.
class DevicesScreen extends ConsumerWidget {
  const DevicesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final ent = ref.watch(entitlementProvider);
    final async = ref.watch(devicesProvider);
    final now = ref.read(clockProvider)();

    Widget content;
    final listed = async.value;
    final accountPremium = listed != null
        ? listed.thisDevice != DeviceAccess.free || listed.devices.isNotEmpty
        : (async.hasError ? ent.hasAccountPremium : true); // loading: spinner
    if (!accountPremium) {
      content = _FreeDevices(
        signedIn: _signedIn(ref),
        onPremium: () => showPremium(context, feature: 'Use on up to 3 devices'),
      );
    } else if (async.hasValue) {
      final list = async.requireValue;
      final used = list.devices.length;
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Premium works on up to ${list.max} devices at once: phones, tablets or web browsers.',
            style: TextStyle(fontSize: 14, height: 1.5, color: p.muted),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: list.max == 0 ? 0 : (used / list.max).clamp(0.0, 1.0),
                    minHeight: 6,
                    backgroundColor: p.raised,
                    color: p.text,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '$used of ${list.max} used',
                key: const ValueKey('devices-used'),
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.text),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (list.thisDevice == DeviceAccess.limit || list.thisDevice == DeviceAccess.removed) ...[
            _Banner(
              text: list.thisDevice == DeviceAccess.removed ? 'This device was signed out of Premium.' : 'Premium isn’t on this device yet.',
              action: 'Use here',
              onTap: () => context.push('/devices/limit'),
            ),
            const SizedBox(height: 12),
          ],
          Container(
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: p.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                if (list.devices.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text('No devices use Premium yet.', style: TextStyle(color: p.muted)),
                  ),
                for (var i = 0; i < list.devices.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: p.border, indent: 16),
                  _DeviceRow(
                    device: list.devices[i],
                    subtitle: _deviceLine(list.devices[i], now),
                    onSignOut: list.devices[i].thisDevice ? null : () => _confirmRemove(context, ref, list.devices[i], list.removalsLeft),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          _InfoNote(_rulesNote),
        ],
      );
    } else if (async.hasError) {
      content = _LoadError(onRetry: () => ref.read(devicesProvider.notifier).reload());
    } else {
      content = const Padding(
        padding: EdgeInsets.only(top: 60),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const ProfilePageHeader('Devices', fallback: '/settings'),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => ref.read(devicesProvider.notifier).reload(),
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(20, 4, 20, 32 + MediaQuery.paddingOf(context).bottom),
                  children: [content],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmRemove(BuildContext context, WidgetRef ref, PremiumDevice d, int removalsLeft) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (removalsLeft <= 0) {
      messenger?.showSnackBar(const SnackBar(content: Text('You’ve signed out 3 devices in the last 30 days. Try again later.')));
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Sign out ${d.displayName}?'),
        content: Text(
          'It stops using Premium right away and keeps working with a Free account. '
          'You can sign out ${removalsLeft - 1} more device${removalsLeft - 1 == 1 ? '' : 's'} in the next 30 days.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            key: const ValueKey('device-remove-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Sign out', style: TextStyle(color: ctx.pal.danger)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(devicesProvider.notifier).remove(d.id);
      messenger?.showSnackBar(SnackBar(content: Text('${d.displayName} was signed out of Premium')));
    } on DeviceRemovalLimitException {
      messenger?.showSnackBar(const SnackBar(content: Text('You’ve signed out 3 devices in the last 30 days. Try again later.')));
    } catch (_) {
      messenger?.showSnackBar(const SnackBar(content: Text('Couldn’t sign the device out. Check your connection and try again.')));
    }
  }
}

bool _signedIn(WidgetRef ref) => (ref.watch(authStateProvider).value ?? ref.read(authServiceProvider).current).signedIn;

/// No Premium on the account. A guest is first offered to sign in: devices belong
/// to an account.
class _FreeDevices extends StatelessWidget {
  const _FreeDevices({required this.signedIn, required this.onPremium});
  final bool signedIn;
  final VoidCallback onPremium;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Column(
      key: const ValueKey('devices-free'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: Container(
            width: 56,
            height: 56,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(16)),
            child: Icon(Icons.devices_rounded, color: p.text, size: 28),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'Free works on all your devices',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, height: 1.25, color: p.text),
        ),
        const SizedBox(height: 8),
        Text(
          signedIn ? 'Sign in with the same account on your phone, tablet or browser. Premium works on up to 3 of them at once; you’ll manage them here.' : 'You’re using Solo Tube as a guest. Sign in to keep your words and streak on your phone, tablet or browser. Premium works on up to 3 of them at once; you’ll manage them here.',
          style: TextStyle(fontSize: 15, height: 1.5, color: p.muted),
        ),
        const SizedBox(height: 22),
        if (!signedIn) ...[
          PrimaryButton(key: const ValueKey('devices-sign-in'), label: 'Sign in', height: 52, onPressed: () => context.push('/signin')),
          const SizedBox(height: 10),
          SecondaryButton(label: 'See Premium', height: 52, onPressed: onPremium),
        ] else
          PrimaryButton(label: 'See Premium', height: 52, onPressed: onPremium),
      ],
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({required this.device, required this.subtitle, required this.onSignOut});
  final PremiumDevice device;
  final String subtitle;
  final VoidCallback? onSignOut;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      key: ValueKey('device-${device.id}'),
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(12)),
            child: Icon(_deviceIcon(device), size: 20, color: p.muted),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  device.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: p.text),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: p.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (device.thisDevice)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(999)),
              child: Text(
                'This device',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.text),
              ),
            )
          else
            TextButton(
              key: ValueKey('device-signout-${device.id}'),
              onPressed: onSignOut,
              style: TextButton.styleFrom(foregroundColor: p.danger, minimumSize: const Size(44, 40)),
              child: const Text('Sign out', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.action, required this.onTap});
  final String text, action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(12)),
      child: Row(
        children: [
          Expanded(
            child: Text(text, style: TextStyle(fontSize: 13, height: 1.4, color: p.text)),
          ),
          TextButton(onPressed: onTap, child: Text(action)),
        ],
      ),
    );
  }
}

class _InfoNote extends StatelessWidget {
  const _InfoNote(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline_rounded, size: 16, color: p.muted),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: TextStyle(fontSize: 12, height: 1.5, color: p.muted)),
        ),
      ],
    );
  }
}

class _LoadError extends StatelessWidget {
  const _LoadError({required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(top: 40),
      child: Column(
        children: [
          Text(
            'Couldn’t load your devices. Check your connection.',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.muted),
          ),
          const SizedBox(height: 12),
          TextButton(onPressed: onRetry, child: const Text('Try again')),
        ],
      ),
    );
  }
}

/// Route /devices/limit (design: DeviceLimit): the account's Premium is on 3 other
/// devices, or this device was signed out of it. Pick a device to sign out so this
/// one gets Premium, or keep going with Free here.
class DeviceLimitScreen extends ConsumerStatefulWidget {
  const DeviceLimitScreen({super.key});

  @override
  ConsumerState<DeviceLimitScreen> createState() => _DeviceLimitScreenState();
}

class _DeviceLimitScreenState extends ConsumerState<DeviceLimitScreen> {
  String? _picked;
  bool _busy = false;
  String? _error;

  void _leave() => context.canPop() ? context.pop() : context.go('/home');

  Future<void> _continueFree() async {
    final ent = ref.read(entitlementProvider);
    await ref.read(localStoreProvider).setDeviceLimitDismissed(ent.premiumUntil?.toIso8601String() ?? 'none');
    if (mounted) _leave();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await action();
      if (!mounted) return;
      if (ref.read(entitlementProvider).isPremium) {
        HapticFeedback.mediumImpact();
        messenger?.showSnackBar(const SnackBar(content: Text('Premium is on for this device')));
        _leave();
        return;
      }
      setState(() => _busy = false);
    } on DeviceRemovalLimitException {
      setState(() => _error = 'You’ve signed out 3 devices in the last 30 days. Try again later, or keep going with Free here.');
    } on DeviceLimitException catch (e) {
      ref.read(devicesProvider.notifier).show(e.devices);
      setState(() => _error = 'Another device took the last place. Pick a device to sign out.');
    } catch (_) {
      setState(() => _error = 'Something went wrong. Check your connection and try again.');
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final async = ref.watch(devicesProvider);
    final now = ref.read(clockProvider)();
    final list = async.value;
    final others = [
      for (final d in list?.devices ?? const <PremiumDevice>[])
        if (!d.thisDevice) d,
    ];
    final removed = list?.thisDevice == DeviceAccess.removed;
    final full = list != null && list.devices.where((d) => !d.thisDevice).length >= list.max;
    final picked = others.where((d) => d.id == _picked).firstOrNull ?? (others.length == 1 ? others.first : null);
    final noRemovals = list != null && list.removalsLeft <= 0;

    // The account has no Premium (Free, the static preview): nothing to choose here.
    final noPremium = list != null && list.thisDevice == DeviceAccess.free && list.devices.isEmpty;

    final Widget body;
    if (noPremium) {
      body = _FreeDevices(
        signedIn: _signedIn(ref),
        onPremium: () {
          final router = GoRouter.of(context);
          _leave();
          router.push(Uri(path: '/premium', queryParameters: {'feature': 'Use on up to 3 devices'}).toString());
        },
      );
    } else if (list == null && async.hasError) {
      body = _LoadError(onRetry: () => ref.read(devicesProvider.notifier).reload());
    } else if (list == null) {
      body = const Padding(
        padding: EdgeInsets.only(top: 80),
        child: Center(child: CircularProgressIndicator()),
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              width: 56,
              height: 56,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(16)),
              child: Icon(Icons.devices_rounded, color: p.text, size: 28),
            ),
          ),
          const SizedBox(height: 16),
          Semantics(
            header: true,
            child: Text(
              removed && !full ? 'This device was signed out of Premium' : 'Premium is already on ${list.max} devices',
              key: const ValueKey('device-limit-title'),
              style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, height: 1.2, letterSpacing: -0.4, color: p.text),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            full
                ? 'Pick one to sign out so you can use Premium on this device. Or keep going here with a free account.'
                : removed
                ? 'It was signed out from another device. You can use Premium here again, or keep going with a free account.'
                : 'There’s a free place for this device.',
            style: TextStyle(fontSize: 15, height: 1.5, color: p.muted),
          ),
          const SizedBox(height: 20),
          if (full)
            for (final d in others) ...[
              _PickRow(device: d, subtitle: _deviceLine(d, now), selected: picked?.id == d.id, onTap: _busy ? null : () => setState(() => _picked = d.id)),
              const SizedBox(height: 10),
            ],
          const SizedBox(height: 4),
          _InfoNote('You can remove ${list.max} devices every 30 days (${list.removalsLeft} left). Devices unused for 60 days are removed automatically.'),
          if (_error != null) ...[
            const SizedBox(height: 14),
            Semantics(
              liveRegion: true,
              child: Text(
                _error!,
                key: const ValueKey('device-limit-error'),
                style: TextStyle(fontSize: 13, height: 1.45, color: p.danger),
              ),
            ),
          ],
        ],
      );
    }

    final String? cta;
    VoidCallback? onCta;
    if (list == null || noPremium) {
      cta = null;
    } else if (full) {
      cta = picked == null ? 'Pick a device to sign out' : 'Sign out ${picked.displayName}';
      if (picked != null && !noRemovals) onCta = () => _run(() => ref.read(devicesProvider.notifier).remove(picked.id, claim: true));
    } else {
      cta = 'Use Premium on this device';
      onCta = () => _run(() => ref.read(devicesProvider.notifier).claim());
    }

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Placed like the Premium screen's Close (the same inset as every header).
            Padding(
              padding: const EdgeInsets.only(top: 4, right: 8),
              child: Align(
                alignment: Alignment.centerRight,
                child: IconButton(
                  onPressed: _leave,
                  icon: Icon(Icons.close_rounded, color: p.muted),
                  tooltip: 'Close',
                ),
              ),
            ),
            Expanded(
              child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(24, 0, 24, 16), child: body),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (cta != null) ...[
                    PrimaryButton(key: const ValueKey('device-limit-cta'), label: cta, height: 54, loading: _busy, onPressed: _busy ? null : onCta),
                    const SizedBox(height: 10),
                  ],
                  if (!noPremium)
                    SecondaryButton(
                      key: const ValueKey('device-limit-free'),
                      label: 'Continue with Free on this device',
                      onPressed: _busy ? null : _continueFree,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PickRow extends StatelessWidget {
  const _PickRow({required this.device, required this.subtitle, required this.selected, required this.onTap});
  final PremiumDevice device;
  final String subtitle;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      button: true,
      child: Material(
        color: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: selected ? p.text : p.border, width: selected ? 1.5 : 1),
        ),
        child: InkWell(
          key: ValueKey('pick-${device.id}'),
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Icon(_deviceIcon(device), size: 22, color: p.muted),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        device.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: p.text),
                      ),
                      const SizedBox(height: 2),
                      Text(subtitle, style: TextStyle(fontSize: 12, color: p.muted)),
                    ],
                  ),
                ),
                Container(
                  width: 22,
                  height: 22,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: selected ? p.text : p.faint, width: 2),
                  ),
                  child: selected
                      ? Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(color: p.text, shape: BoxShape.circle),
                        )
                      : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
