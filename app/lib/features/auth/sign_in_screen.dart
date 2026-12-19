import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../auth/auth_service.dart';
import '../../core/providers.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';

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
    context.go('/home');
  } else {
    context.go('/onboarding/language');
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
      setState(() => _error = 'Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _sendCode() async {
    final email = _email.text.trim();
    if (!_emailRe.hasMatch(email)) {
      setState(() => _error = 'Please enter a valid email address.');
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
    if (ref.read(profileProvider).onboarded && context.canPop()) return context.pop();
    context.go(ref.read(profileProvider).onboarded ? '/home' : '/onboarding/language');
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final auth = ref.watch(authServiceProvider);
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
                          onPressed: () => context.canPop() ? context.pop() : context.go('/welcome'),
                          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                          tooltip: 'Back',
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const ScreenTitle(
                      'Save your progress',
                      subtitle: 'Sign in to keep your saved words, streak and history on every device.',
                    ),
                    const SizedBox(height: 32),
                    if (auth.supportsApple) ...[
                      _ProviderButton(
                        label: 'Continue with Apple',
                        icon: const Icon(Icons.apple, size: 22),
                        filled: true,
                        busy: _busy == 'apple',
                        onPressed: _busy == null ? () => _run('apple', auth.signInWithApple) : null,
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (auth.supportsGoogle)
                      _ProviderButton(
                        label: 'Continue with Google',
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
                              child: Text('or use your email', style: TextStyle(fontSize: 13, color: p.muted)),
                            ),
                            Expanded(child: Divider(color: p.border)),
                          ],
                        ),
                      ),
                      Text(
                        'Email',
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
                          hintStyle: const TextStyle(color: Color(0xFF7A7A7A)),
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
                      PrimaryButton(
                        label: 'Send me a 6-digit code',
                        height: 54,
                        loading: _busy == 'email',
                        onPressed: _busy == null ? _sendCode : null,
                      ),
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
                          'Sign-in is not available in this preview. Continue as a guest: everything works, and it stays on this device.',
                          style: TextStyle(fontSize: 14, height: 1.5, color: p.text2),
                        ),
                      ),
                    if (_error != null) ...[
                      const SizedBox(height: 16),
                      Text(_error!, style: const TextStyle(fontSize: 14, color: Color(0xFFFF8A80))),
                    ],
                    const Spacer(),
                    const SizedBox(height: 16),
                    TextButton(
                      onPressed: _busy == null ? _guest : null,
                      style: TextButton.styleFrom(foregroundColor: p.text, minimumSize: const Size.fromHeight(48)),
                      child: const Text(
                        'Continue as guest',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'By continuing you agree to our Terms and Privacy Policy.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, height: 1.5, color: p.muted),
                    ),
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
  const _ProviderButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.filled = false,
    this.busy = false,
  });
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
          backgroundColor: filled ? Colors.white : p.surface,
          foregroundColor: filled ? StColors.bg : p.text,
          side: BorderSide(color: filled ? Colors.white : p.border),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, fontFamily: 'Inter'),
        ),
        child: busy
            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
            : Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [icon, const SizedBox(width: 10), Text(label)],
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
