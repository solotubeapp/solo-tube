import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../auth/auth_service.dart';
import '../../core/onboarding_gate.dart';
import '../../core/providers.dart';
import '../../theme/colors.dart';
import '../../widgets/legal_line.dart';
import '../../widgets/sheets.dart';

/// "Sign in to keep your words": shown the first time a guest saves something.
/// Returns without blocking: guests can always continue.
Future<void> showGuestPrompt(BuildContext context, WidgetRef ref) async {
  final auth = ref.read(authServiceProvider);
  if (!auth.current.isGuest && auth.current.signedIn) return;
  if (!auth.supportsGoogle && !auth.supportsEmail) return; // preview without sign-in
  final local = ref.read(localStoreProvider);
  if (local.settings['guest_prompt_shown'] == true) return;
  await local.mergeSettings({'guest_prompt_shown': true});
  if (!context.mounted) return;
  await showSignInSheet(
    context,
    ref,
    icon: Icons.bookmark_rounded,
    title: 'Sign in to keep your words',
    body: 'You’re using Solo Tube as a guest. Sign in and everything you’ve done so far (saved words, history, streak) moves to your account.',
  );
}

/// The sign-in sheet (design GuestPrompt): Apple, Google and email, then "Not now".
/// Apple and Google sign in right here and keep the learner where they are; email
/// continues on the sign-in screen (it needs a code). Returns whether the learner
/// signed in.
///
/// [emailReturnTo]: where the email flow (which leaves for the sign-in screen)
/// comes back to once signed in; by default it ends where sign-in usually does.
Future<bool> showSignInSheet(
  BuildContext context,
  WidgetRef ref, {
  required IconData icon,
  required String title,
  required String body,
  String? emailReturnTo,
}) async {
  final ok = await showAppSheet<bool>(
    context: context,
    builder: (_) => SignInSheet(icon: icon, title: title, body: body, emailReturnTo: emailReturnTo),
  );
  return ok == true;
}

class SignInSheet extends ConsumerStatefulWidget {
  const SignInSheet({super.key, required this.icon, required this.title, required this.body, this.emailReturnTo});
  final IconData icon;
  final String title, body;
  final String? emailReturnTo;

  @override
  ConsumerState<SignInSheet> createState() => _SignInSheetState();
}

class _SignInSheetState extends ConsumerState<SignInSheet> {
  String? _busy, _error;

  Future<void> _run(String key, Future<void> Function() f) async {
    setState(() {
      _busy = key;
      _error = null;
    });
    try {
      await f();
      if (!ref.read(authServiceProvider).current.signedIn) return; // cancelled
      // Adopt the account's profile without leaving the screen the learner is on.
      try {
        final me = await ref.read(repositoryProvider).me();
        await ref.read(profileProvider.notifier).adoptServer(me);
      } catch (_) {
        // Retried on the next launch.
      }
      if (mounted) Navigator.of(context).pop(true);
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final auth = ref.watch(authServiceProvider);
    final none = !auth.supportsApple && !auth.supportsGoogle && !auth.supportsEmail;
    return SheetSurface(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 14),
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(16)),
            child: Icon(widget.icon, color: p.accent),
          ),
          const SizedBox(height: 12),
          Semantics(
            header: true,
            child: Text(widget.title, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, height: 1.25)),
          ),
          const SizedBox(height: 12),
          Text(widget.body, style: TextStyle(fontSize: 14, height: 1.5, color: p.muted)),
          const SizedBox(height: 18),
          if (auth.supportsApple) ...[
            _SheetButton(
              label: 'Continue with Apple',
              icon: const Icon(Icons.apple, size: 20),
              filled: true,
              busy: _busy == 'apple',
              onPressed: _busy == null ? () => _run('apple', auth.signInWithApple) : null,
            ),
            const SizedBox(height: 8),
          ],
          if (auth.supportsGoogle) ...[
            _SheetButton(
              label: 'Continue with Google',
              icon: const _GoogleMark(),
              busy: _busy == 'google',
              onPressed: _busy == null ? () => _run('google', auth.signInWithGoogle) : null,
            ),
            const SizedBox(height: 8),
          ],
          if (auth.supportsEmail)
            _SheetButton(
              label: 'Continue with email',
              icon: const Icon(Icons.near_me_outlined, size: 19),
              onPressed: _busy == null
                  ? () {
                      final router = GoRouter.of(context);
                      final back = widget.emailReturnTo;
                      if (back != null) ref.read(onboardingGateProvider).returnAfterSignIn(back);
                      Navigator.of(context).pop(false);
                      router.push('/signin');
                    }
                  : null,
            ),
          if (none) Text('Sign-in is not available in this preview.', style: TextStyle(fontSize: 14, height: 1.5, color: p.text2)),
          if (_error != null) ...[const SizedBox(height: 12), Text(_error!, style: TextStyle(fontSize: 14, color: p.danger))],
          const SizedBox(height: 6),
          Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              style: TextButton.styleFrom(foregroundColor: p.muted, minimumSize: const Size(88, 44)),
              child: const Text('Not now', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            ),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Center(child: LegalConsentLine()),
          ),
        ],
      ),
    );
  }
}

class _SheetButton extends StatelessWidget {
  const _SheetButton({required this.label, required this.icon, required this.onPressed, this.filled = false, this.busy = false});
  final String label;
  final Widget icon;
  final VoidCallback? onPressed;
  final bool filled, busy;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final bg = filled ? p.primaryFill : p.raised;
    final fg = filled ? p.primaryInk : p.text;
    return SizedBox(
      height: 52,
      width: double.infinity,
      child: FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: bg,
          foregroundColor: fg,
          disabledBackgroundColor: bg,
          disabledForegroundColor: fg.withValues(alpha: 0.6),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
        ),
        child: busy
            ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: fg))
            : Row(mainAxisAlignment: MainAxisAlignment.center, children: [icon, const SizedBox(width: 10), Text(label)]),
      ),
    );
  }
}

/// Google's "G" (four colors), drawn so it needs no asset.
class _GoogleMark extends StatelessWidget {
  const _GoogleMark();
  @override
  Widget build(BuildContext context) => const SizedBox(width: 18, height: 18, child: CustomPaint(painter: GoogleMarkPainter()));
}

/// Paints Google's "G" in its four colours; it never changes, so never repaints.
class GoogleMarkPainter extends CustomPainter {
  const GoogleMarkPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTWH(1.8, 1.8, size.width - 3.6, size.height - 3.6);
    final w = size.width * 0.2;
    Paint arc(Color c) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = w;
    const deg = 3.14159265 / 180;
    canvas.drawArc(r, -40 * deg, -100 * deg, false, arc(const Color(0xFFEA4335))); // red, top
    canvas.drawArc(r, -140 * deg, -95 * deg, false, arc(const Color(0xFFFBBC05))); // yellow, left
    canvas.drawArc(r, 125 * deg, -95 * deg, false, arc(const Color(0xFF34A853))); // green, bottom
    canvas.drawArc(r, 30 * deg, -40 * deg, false, arc(const Color(0xFF4285F4))); // blue, right
    canvas.drawRect(Rect.fromLTWH(size.width / 2, size.height / 2 - w / 2, size.width / 2 - 1.8 + w / 2, w), Paint()..color = const Color(0xFF4285F4));
  }

  @override
  bool shouldRepaint(GoogleMarkPainter old) => false;
}
