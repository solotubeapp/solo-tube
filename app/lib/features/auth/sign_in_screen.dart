import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../auth/auth_service.dart';
import '../../core/onboarding_gate.dart';
import '../../core/providers.dart';
import '../../l10n/onboarding_strings.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/legal_line.dart';
import '../../widgets/nav.dart';

final _emailRe = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

/// After a successful sign-in: adopt the account's profile and go where it makes sense.
Future<void> afterSignIn(BuildContext context, WidgetRef ref) async {
  final profile = ref.read(profileProvider.notifier);
  try {
    final me = await ref.read(repositoryProvider).me();
    await profile.adoptServer(me);
    if (me.onboarded && !ref.read(profileProvider).onboarded) await profile.completeOnboarding();
  } catch (_) {
    // Profile sync is retried on next launch.
  }
  if (!context.mounted) return;
  if (ref.read(profileProvider).onboarded) {
    context.go(ref.read(onboardingGateProvider).takePending());
  } else {
    // The level step (the gate opens the language picker first if none is chosen).
    context.go('/onboarding/level');
  }
}

class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key});

  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  final _email = TextEditingController();
  String? _busy; // which button is working
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _run(String key, Future<void> Function() f, {bool done = true}) async {
    setState(() {
      _busy = key;
      _error = null;
    });
    try {
      await f();
      if (done && mounted && ref.read(authServiceProvider).current.signedIn) await afterSignIn(context, ref);
    } on AuthException catch (e) {
      setState(() => _error = e.message);
    } catch (e) {
      setState(() => _error = ref.read(signInStringsProvider).somethingWentWrong);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _sendCode() async {
    final email = _email.text.trim();
    if (!_emailRe.hasMatch(email)) {
      setState(() => _error = ref.read(signInStringsProvider).invalidEmail);
      return;
    }
    await _run('email', () async {
      await ref.read(authServiceProvider).startEmail(email);
      if (mounted) context.push('/signin/code', extra: email);
    }, done: false);
  }

  Future<void> _guest() async {
    await ref.read(authServiceProvider).ensureGuest().catchError((_) {});
    if (!mounted) return;
    // Opened from a screen (Profile, a save prompt): go back there.
    if (ref.read(profileProvider).onboarded && context.canPop()) return popOrGo(context, '/home');
    context.go(ref.read(profileProvider).onboarded ? ref.read(onboardingGateProvider).takePending() : '/onboarding/level');
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final auth = ref.watch(authServiceProvider);
    // Opened from Welcome: the learner's language; after onboarding: English.
    final s = ref.watch(signInStringsProvider);
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, c) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: c.maxHeight - 32),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Transform.translate(
                        offset: const Offset(-10, 0),
                        child: IconButton(
                          onPressed: () => popOrGo(context, '/welcome'),
                          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                          tooltip: s.back,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    ScreenTitle(s.signInTitle, subtitle: s.signInSubtitle),
                    const SizedBox(height: 32),
                    if (auth.supportsApple) ...[
                      _ProviderButton(
                        label: s.continueWithApple,
                        icon: const Icon(Icons.apple, size: 22),
                        filled: true,
                        busy: _busy == 'apple',
                        onPressed: _busy == null ? () => _run('apple', auth.signInWithApple) : null,
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (auth.supportsGoogle)
                      _ProviderButton(
                        label: s.continueWithGoogle,
                        icon: const _GoogleG(),
                        busy: _busy == 'google',
                        onPressed: _busy == null ? () => _run('google', auth.signInWithGoogle) : null,
                      ),
                    if (auth.supportsEmail) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Row(
                          children: [
                            Expanded(child: Divider(color: p.border)),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              child: Text(s.orUseEmail, style: TextStyle(fontSize: 13, color: p.muted)),
                            ),
                            Expanded(child: Divider(color: p.border)),
                          ],
                        ),
                      ),
                      Text(
                        s.emailLabel,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.text2),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _email,
                        keyboardType: TextInputType.emailAddress,
                        autofillHints: const [AutofillHints.email],
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _sendCode(),
                        style: const TextStyle(fontSize: 16),
                        decoration: InputDecoration(
                          hintText: 'you@example.com',
                          hintStyle: TextStyle(color: p.isDark ? const Color(0xFF7A7A7A) : p.muted),
                          filled: true,
                          fillColor: p.surface,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 17),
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
                      const SizedBox(height: 12),
                      PrimaryButton(label: s.sendCode, height: 54, loading: _busy == 'email', onPressed: _busy == null ? _sendCode : null),
                    ],
                    if (!auth.supportsGoogle && !auth.supportsEmail)
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: p.surface,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: p.border),
                        ),
                        child: Text(
                          s.signInUnavailable,
                          style: TextStyle(fontSize: 14, height: 1.5, color: p.text2),
                        ),
                      ),
                    if (_error != null) ...[const SizedBox(height: 16), Text(_error!, style: TextStyle(fontSize: 14, color: p.danger))],
                    const Spacer(),
                    const SizedBox(height: 16),
                    TextButton(
                      onPressed: _busy == null ? _guest : null,
                      style: TextButton.styleFrom(foregroundColor: p.text, minimumSize: const Size.fromHeight(48)),
                      child: Text(s.continueAsGuest, textAlign: TextAlign.center, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(height: 8),
                    LegalConsentLine.of(s),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProviderButton extends StatelessWidget {
  const _ProviderButton({required this.label, required this.icon, required this.onPressed, this.filled = false, this.busy = false});
  final String label;
  final Widget icon;
  final VoidCallback? onPressed;
  final bool filled, busy;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return SizedBox(
      height: 54,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          backgroundColor: filled ? p.primaryFill : p.surface,
          foregroundColor: filled ? p.primaryInk : p.text,
          side: BorderSide(color: filled ? p.primaryFill : p.border),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, fontFamily: 'Inter'),
        ),
        child: busy
            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
            : Row(
                mainAxisAlignment: MainAxisAlignment.center,
                // A long label (Vietnamese at large text on a narrow phone) shrinks to fit.
                children: [
                  icon,
                  const SizedBox(width: 10),
                  Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1))),
                ],
              ),
      ),
    );
  }
}

class _GoogleG extends StatelessWidget {
  const _GoogleG();
  @override
  Widget build(BuildContext context) => Container(
    width: 20,
    height: 20,
    alignment: Alignment.center,
    decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
    child: const Text(
      'G',
      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Color(0xFF4285F4)),
    ),
  );
}
