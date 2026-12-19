import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/colors.dart';
import '../../auth/auth_service.dart';
import '../../core/providers.dart';
import '../../l10n/onboarding_strings.dart';
import '../../widgets/common.dart';
import 'sign_in_screen.dart';
import '../../widgets/nav.dart';

class OtpScreen extends ConsumerStatefulWidget {
  const OtpScreen({super.key, required this.email});
  final String email;

  @override
  ConsumerState<OtpScreen> createState() => _OtpScreenState();
}

class _OtpScreenState extends ConsumerState<OtpScreen> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    if (_code.text.length != 6 || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(authServiceProvider).verifyEmail(widget.email, _code.text);
      if (mounted) await afterSignIn(context, ref);
    } on AuthException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = ref.read(signInStringsProvider).somethingWentWrong);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resend() async {
    try {
      await ref.read(authServiceProvider).startEmail(widget.email);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ref.read(signInStringsProvider).codeSent)));
    } on AuthException catch (e) {
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = ref.watch(signInStringsProvider);
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Transform.translate(
                  offset: const Offset(-10, 0),
                  child: IconButton(
                    onPressed: () => popOrGo(context, '/signin'),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                    tooltip: s.back,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              ScreenTitle(s.otpTitle, subtitle: s.otpSubtitle(widget.email)),
              const SizedBox(height: 28),
              TextField(
                controller: _code,
                autofocus: true,
                keyboardType: TextInputType.number,
                autofillHints: const [AutofillHints.oneTimeCode],
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700, letterSpacing: 12),
                onChanged: (v) {
                  if (v.length == 6) _verify();
                },
                decoration: InputDecoration(
                  hintText: '••••••',
                  filled: true,
                  fillColor: p.surface,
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
              if (_error != null) ...[const SizedBox(height: 12), Text(_error!, style: TextStyle(fontSize: 14, color: context.pal.danger))],
              const SizedBox(height: 16),
              PrimaryButton(label: s.verify, height: 54, loading: _busy, onPressed: _verify),
              const SizedBox(height: 8),
              TextButton(
                onPressed: _resend,
                style: TextButton.styleFrom(foregroundColor: p.muted),
                child: Text(s.resendCode),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
