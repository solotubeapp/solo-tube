import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/events.dart';
import '../../core/growth.dart';
import '../../core/providers.dart';
import '../../core/share_link.dart';
import '../../models/growth.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/nav.dart';

/// Route /invite (design: Referral): the learner's invite link, what it earned, and
/// a place to claim a friend's code. Guests are asked to sign in; the static preview
/// explains that invites work in the app. [code] comes from an invite link.
class InviteScreen extends ConsumerStatefulWidget {
  const InviteScreen({super.key, this.code});
  final String? code;

  @override
  ConsumerState<InviteScreen> createState() => _InviteScreenState();
}

class _InviteScreenState extends ConsumerState<InviteScreen> {
  final _field = TextEditingController();
  bool _claiming = false;
  String? _error;
  Redemption? _claimed;

  /// The opened link's code is not a code (/i/xx): say so instead of ignoring it.
  bool get _badLink {
    final code = widget.code;
    return code != null && inviteCodeFrom(code) == null;
  }

  @override
  void initState() {
    super.initState();
    final code = widget.code;
    if (code != null && !_badLink) Future.microtask(() => ref.read(pendingInviteProvider.notifier).set(code));
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  bool get _signedIn => (ref.read(authStateProvider).value ?? ref.read(authServiceProvider).current).signedIn;

  /// Claims [raw] (a code or a pasted invite link). Guests keep it and sign in first.
  Future<void> _claim(String raw) async {
    final code = inviteCodeFrom(raw);
    if (code == null) {
      setState(() => _error = 'Enter the code from your friend’s invite, like ABC2345.');
      return;
    }
    FocusScope.of(context).unfocus();
    if (!_signedIn) {
      await ref.read(pendingInviteProvider.notifier).set(code);
      if (!mounted) return;
      setState(() => _error = null);
      await _signInThenClaim();
      return;
    }
    setState(() {
      _claiming = true;
      _error = null;
    });
    try {
      final r = await ref.read(referralProvider.notifier).redeem(code);
      ref.read(eventsProvider).log('invite_redeem', props: {'already': r.already});
      HapticFeedback.mediumImpact();
      _field.clear();
      if (mounted) setState(() => _claimed = r.redemption);
    } on RedeemException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = const RedeemException('offline').message);
    } finally {
      if (mounted) setState(() => _claiming = false);
    }
  }

  Future<void> _signInThenClaim() async {
    await context.push('/signin');
    if (!mounted || !_signedIn) return;
    final pending = ref.read(pendingInviteProvider);
    if (pending != null) await _claim(pending.code);
  }

  Future<void> _copy(String text, String done) async {
    HapticFeedback.selectionClick();
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(done)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Couldn't copy on this device.")));
    }
  }

  Future<void> _shareInvite(BuildContext button, ReferralInfo info) async {
    HapticFeedback.selectionClick();
    final box = button.findRenderObject() as RenderBox?;
    ref.read(eventsProvider).log('invite_share');
    final outcome = await shareLink(
      title: 'Join me on Solo Tube',
      text: 'I’m learning English with real YouTube videos on Solo Tube. Join with my invite and we both get +${info.reward} free translations:',
      url: info.url,
      origin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
    );
    if (button.mounted) showShareOutcome(button, outcome);
  }

  @override
  Widget build(BuildContext context) {
    final online = ref.watch(growthRepositoryProvider).online;
    final auth = ref.watch(authStateProvider).value ?? ref.read(authServiceProvider).current;
    final pending = ref.watch(pendingInviteProvider);
    final info = ref.watch(referralProvider);

    // A pending code this account can no longer use is dropped quietly.
    final data = info.value;
    if (data != null && pending != null && !data.canRedeem && _claimed == null && !_claiming) {
      Future.microtask(() => ref.read(pendingInviteProvider.notifier).clear());
    }

    final List<Widget> body;
    if (!online) {
      body = _staticBody(pending);
    } else if (!auth.signedIn) {
      body = _guestBody(pending);
    } else {
      body = info.when(
        data: (i) => i == null ? _guestBody(pending) : _accountBody(i, pending),
        loading: () => [const _Hero(), const SizedBox(height: 40), const Center(child: CircularProgressIndicator(strokeWidth: 2.5))],
        error: (_, _) => [
          const _Hero(),
          const SizedBox(height: 16),
          MessageView(
            icon: Icons.wifi_off_rounded,
            title: "Couldn't load your invite link",
            body: 'Check your connection and try again.',
            action: 'Try again',
            onAction: () => ref.invalidate(referralProvider),
          ),
        ],
      );
    }

    if (_badLink) {
      final shown = widget.code!.length > 24 ? '${widget.code!.substring(0, 24)}…' : widget.code!;
      body.insertAll(0, [
        _Note(
          key: const ValueKey('invite-bad-link'),
          icon: Icons.link_off_rounded,
          title: 'This invite link isn’t valid',
          body:
              '“$shown” isn’t an invite code. Check the link your friend sent, or ask them for their code (like ABC2345).'
              '${pending != null ? ' Your earlier code ${pending.code} is still saved.' : ''}',
        ),
        const SizedBox(height: 16),
      ]);
    }

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 10, 8, 0), // same inset as every page header
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => popOrGo(context, '/profile'),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                    tooltip: 'Back',
                  ),
                  const Text('Invite friends', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                ],
              ),
            ),
            Expanded(
              child: ListView(padding: const EdgeInsets.fromLTRB(20, 12, 20, 30), children: body),
            ),
          ],
        ),
      ),
    );
  }

  // Static preview: no accounts here, so no invites; say where they work. ----------
  List<Widget> _staticBody(PendingInvite? pending) {
    final p = context.pal;
    return [
      const _Hero(),
      const SizedBox(height: 16),
      _Note(
        icon: Icons.phone_iphone_rounded,
        title: 'Invites work in the Solo Tube app',
        body: 'Install Solo Tube and sign in to get your own invite link. This web preview has no accounts, so it can’t give or claim invites.',
      ),
      if (pending != null) ...[
        const SizedBox(height: 16),
        Text(
          'Your invite code',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.text2),
        ),
        const SizedBox(height: 8),
        _LinkBox(text: pending.code, onCopy: () => _copy(pending.code, 'Code copied')),
        const SizedBox(height: 8),
        Text(
          'In the app, sign in and open Profile › Invite friends › Have a code? to claim +100 translations.',
          style: TextStyle(fontSize: 13, height: 1.45, color: p.muted),
        ),
      ],
      const SizedBox(height: 20),
      const _HowItWorks(),
    ];
  }

  // Guests: a sign-in away from a link; a code can be typed and kept. ---------------
  List<Widget> _guestBody(PendingInvite? pending) {
    return [
      if (pending != null) ...[_PendingCard(code: pending.code, signedIn: false, busy: false, onClaim: _signInThenClaim), const SizedBox(height: 16)],
      const _Hero(),
      const SizedBox(height: 16),
      PrimaryButton(key: const ValueKey('invite-sign-in'), label: 'Sign in to get your link', height: 54, onPressed: () => context.push('/signin')),
      const SizedBox(height: 22),
      if (pending == null) ...[_codeField(), const SizedBox(height: 22)],
      const _HowItWorks(),
    ];
  }

  // Signed in. -------------------------------------------------------------------
  List<Widget> _accountBody(ReferralInfo i, PendingInvite? pending) {
    final p = context.pal;
    final claimed = _claimed;
    return [
      if (claimed != null) ...[
        _ClaimedCard(redemption: claimed),
        const SizedBox(height: 16),
      ] else if (pending != null && i.canRedeem) ...[
        _PendingCard(code: pending.code, signedIn: true, busy: _claiming, error: _error, onClaim: () => _claim(pending.code)),
        const SizedBox(height: 16),
      ],
      _Hero(reward: i.reward),
      const SizedBox(height: 16),
      Text(
        'Your invite link',
        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.text2),
      ),
      const SizedBox(height: 8),
      _LinkBox(key: const ValueKey('invite-link'), text: ShareUrl(i.url).display, onCopy: () => _copy(i.url, 'Invite link copied')),
      const SizedBox(height: 16),
      Builder(
        builder: (button) => SecondaryButton(
          key: const ValueKey('invite-share'),
          label: 'Share invite',
          icon: const Icon(Icons.ios_share_rounded, size: 18),
          onPressed: () => _shareInvite(button, i),
        ),
      ),
      const SizedBox(height: 22),
      Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          const Expanded(
            child: Text('Friends invited', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          ),
          Text(
            '+${i.bonusEarned} earned',
            key: const ValueKey('invite-earned'),
            style: TextStyle(fontSize: 13, color: p.muted),
          ),
        ],
      ),
      const SizedBox(height: 10),
      if (i.friends.isEmpty)
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16)),
          child: Text('No friends yet. When someone signs up with your link, they show up here.', style: TextStyle(fontSize: 14, height: 1.45, color: p.muted)),
        )
      else
        _FriendList(friends: i.friends, reward: i.reward),
      if (i.joined > i.friends.length) ...[
        const SizedBox(height: 8),
        Text('and ${i.joined - i.friends.length} more', style: TextStyle(fontSize: 13, color: p.muted)),
      ],
      if (i.pending > 0) ...[
        const SizedBox(height: 8),
        Text(
          'Your +${i.reward} for a friend arrives once they’ve watched 10 minutes or saved 3 words.',
          key: const ValueKey('invite-pending-note'),
          style: TextStyle(fontSize: 13, height: 1.45, color: p.muted),
        ),
      ],
      const SizedBox(height: 22),
      if (i.redeemed != null && claimed == null)
        _Note(
          icon: Icons.redeem_rounded,
          title: i.redeemed!.inviterName.isEmpty ? 'You joined with a friend’s invite' : 'You joined with ${i.redeemed!.inviterName}’s invite',
          body: '+${i.redeemed!.bonus} translations were added to your account.',
        )
      else if (i.canRedeem && pending == null && claimed == null)
        _codeField(),
      const SizedBox(height: 22),
      _HowItWorks(reward: i.reward, maxRewarded: i.maxRewarded),
    ];
  }

  Widget _codeField() {
    final p = context.pal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Have a code?', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text('Got an invite from a friend? Enter their code to get +100 translations.', style: TextStyle(fontSize: 13, height: 1.45, color: p.muted)),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('invite-code-field'),
                controller: _field,
                textCapitalization: TextCapitalization.characters,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.done,
                maxLength: 40,
                onSubmitted: _claiming ? null : _claim,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, letterSpacing: 1.5),
                decoration: InputDecoration(
                  counterText: '',
                  hintText: 'Invite code',
                  hintStyle: TextStyle(color: p.muted, letterSpacing: 0, fontWeight: FontWeight.w500),
                  filled: true,
                  fillColor: p.surface,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: p.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: p.border),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: p.text),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              height: 52,
              child: FilledButton(
                key: const ValueKey('invite-code-apply'),
                onPressed: _claiming ? null : () => _claim(_field.text),
                style: FilledButton.styleFrom(
                  backgroundColor: p.primaryFill,
                  foregroundColor: p.primaryInk,
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
                ),
                child: _claiming ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: p.muted)) : const Text('Claim'),
              ),
            ),
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(
            _error!,
            key: const ValueKey('invite-error'),
            style: TextStyle(fontSize: 13, height: 1.4, color: p.danger),
          ),
        ],
      ],
    );
  }
}

/// "Give 100, get 100".
class _Hero extends StatelessWidget {
  const _Hero({this.reward = 100});
  final int reward;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: p.isDark ? StColors.greenDeep : StColors.lGreenSoft,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: p.isDark ? const Color(0xFF2D5A3D) : StColors.green.withValues(alpha: 0.35)),
      ),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            alignment: Alignment.center,
            decoration: const BoxDecoration(color: StColors.green, shape: BoxShape.circle),
            child: const Icon(Icons.card_giftcard_rounded, size: 28, color: StColors.greenInk),
          ),
          const SizedBox(height: 10),
          Text(
            'Give $reward, get $reward',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, height: 1.25),
          ),
          const SizedBox(height: 6),
          Text(
            'When a friend signs up with your link, you both get +$reward free translations.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, height: 1.5, color: p.isDark ? const Color(0xFFD6E4DA) : p.text2),
          ),
        ],
      ),
    );
  }
}

class _LinkBox extends StatelessWidget {
  const _LinkBox({super.key, required this.text, required this.onCopy});
  final String text;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      height: 52,
      padding: const EdgeInsets.fromLTRB(16, 0, 6, 0),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 8),
          // 40 px to look at, a full-size touch target (QA round 5: 88x40).
          FilledButton.icon(
            onPressed: onCopy,
            icon: const Icon(Icons.copy_rounded, size: 16),
            label: const Text('Copy'),
            style: FilledButton.styleFrom(
              backgroundColor: p.primaryFill,
              foregroundColor: p.primaryInk,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              minimumSize: const Size(48, 40),
              fixedSize: const Size.fromHeight(40),
              tapTargetSize: MaterialTapTargetSize.padded,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
            ),
          ),
        ],
      ),
    );
  }
}

class _FriendList extends StatelessWidget {
  const _FriendList({required this.friends, required this.reward});
  final List<InvitedFriend> friends;
  final int reward;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16)),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        children: [
          for (final f in friends)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 18,
                    backgroundColor: p.raised,
                    child: Text(
                      f.name.isEmpty ? '?' : f.name.characters.first.toUpperCase(),
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: p.text),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      f.name.isEmpty ? 'A friend' : f.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    f.pending
                        ? 'Pending'
                        : f.rewarded
                        ? '+$reward each'
                        : '+$reward for them',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: f.rewarded && !f.pending ? p.accent : p.muted),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// An invite waiting to be claimed (opened from a link or typed by a guest).
class _PendingCard extends StatelessWidget {
  const _PendingCard({required this.code, required this.signedIn, required this.busy, required this.onClaim, this.error});
  final String code;
  final bool signedIn, busy;
  final VoidCallback onClaim;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      key: const ValueKey('invite-pending'),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: p.accent.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'You’ve been invited',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.accent),
          ),
          const SizedBox(height: 6),
          Text('Claim +100 free translations with code $code', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, height: 1.35)),
          if (!signedIn) ...[
            const SizedBox(height: 6),
            Text('Sign in first so the bonus is saved to your account.', style: TextStyle(fontSize: 13, height: 1.45, color: p.muted)),
          ],
          const SizedBox(height: 14),
          PrimaryButton(
            key: const ValueKey('invite-claim'),
            label: signedIn ? 'Claim +100' : 'Sign in to claim',
            height: 50,
            loading: busy,
            onPressed: onClaim,
          ),
          if (error != null) ...[
            const SizedBox(height: 8),
            Text(
              error!,
              key: const ValueKey('invite-error'),
              style: TextStyle(fontSize: 13, height: 1.4, color: p.danger),
            ),
          ],
        ],
      ),
    );
  }
}

class _ClaimedCard extends StatelessWidget {
  const _ClaimedCard({required this.redemption});
  final Redemption redemption;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final who = redemption.inviterName.isEmpty ? 'your friend' : redemption.inviterName;
    return Container(
      key: const ValueKey('invite-claimed'),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: p.accent.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          Icon(Icons.check_circle_rounded, color: p.accent, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('+${redemption.bonus} translations added', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text('Thanks to $who’s invite.', style: TextStyle(fontSize: 13, color: p.muted)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({super.key, required this.icon, required this.title, required this.body});
  final IconData icon;
  final String title, body;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: p.muted, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, height: 1.35)),
                const SizedBox(height: 4),
                Text(body, style: TextStyle(fontSize: 13, height: 1.45, color: p.muted)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HowItWorks extends StatelessWidget {
  const _HowItWorks({this.reward = 100, this.maxRewarded = 50});
  final int reward, maxRewarded;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget step(int n, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: p.raised, shape: BoxShape.circle),
            child: Text('$n', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(text, style: TextStyle(fontSize: 14, height: 1.45, color: p.text2)),
            ),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('How it works', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const SizedBox(height: 12),
        step(1, 'Share your invite link or code with a friend.'),
        step(2, 'They install Solo Tube and sign up within 7 days, with your link or code.'),
        step(3, 'They get +$reward free translations right away. You get +$reward once they’ve watched 10 minutes or saved 3 words.'),
        Text(
          'One invite per new account and per phone. You earn the bonus for up to $maxRewarded friends, at most 10 a day.',
          style: TextStyle(fontSize: 12, height: 1.45, color: p.muted),
        ),
      ],
    );
  }
}
