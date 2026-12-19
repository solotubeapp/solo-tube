import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/growth.dart';
import '../../core/providers.dart';
import '../../data/repository.dart';
import '../../models/clip.dart';
import '../../widgets/common.dart';
import '../clips/clips_controller.dart';

/// Opens what a link points at once it is known, with a spinner meanwhile and a way
/// out when it can't be opened.
class _LinkOpener extends StatelessWidget {
  const _LinkOpener({required this.error, required this.onRetry});

  /// Null while loading; otherwise what went wrong.
  final ({String title, String body, bool retry})? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final e = error;
    return Scaffold(
      body: SafeArea(
        child: e == null
            ? const Center(child: CircularProgressIndicator(strokeWidth: 2.5))
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: IconButton(onPressed: () => context.go('/home'), icon: const Icon(Icons.close_rounded), tooltip: 'Close'),
                  ),
                  Expanded(
                    child: MessageView(
                      icon: e.retry ? Icons.wifi_off_rounded : Icons.link_off_rounded,
                      title: e.title,
                      body: e.body,
                      action: e.retry ? 'Try again' : 'Go to Home',
                      onAction: e.retry ? onRetry : () => context.go('/home'),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// Route /s/:id: a short share link. Asks the server what it opens (a video at a
/// moment, a clip, a word, Home for a streak card) and goes there.
class ShortLinkScreen extends ConsumerStatefulWidget {
  const ShortLinkScreen({super.key, required this.id});
  final String id;

  @override
  ConsumerState<ShortLinkScreen> createState() => _ShortLinkScreenState();
}

class _ShortLinkScreenState extends ConsumerState<ShortLinkScreen> {
  ({String title, String body, bool retry})? _error;

  @override
  void initState() {
    super.initState();
    Future.microtask(_open);
  }

  Future<void> _open() async {
    if (_error != null) setState(() => _error = null);
    final repo = ref.read(growthRepositoryProvider);
    try {
      final link = await repo.resolve(widget.id);
      if (mounted) context.go(link.path.startsWith('/') ? link.path : '/home');
    } on NotFoundException {
      if (!mounted) return;
      setState(
        () => _error = repo.online
            ? (title: "This link doesn't work", body: 'It may have been mistyped. There’s plenty more to watch on Solo Tube.', retry: false)
            : (title: 'This link opens in the app', body: 'Short links open in the Solo Tube app. This web preview can’t open them.', retry: false),
      );
    } catch (_) {
      if (mounted) setState(() => _error = (title: "Couldn't open the link", body: 'Check your connection and try again.', retry: true));
    }
  }

  @override
  Widget build(BuildContext context) => _LinkOpener(error: _error, onRetry: _open);
}

/// Route /clip/:id: a shared clip, opened in the Clips feed (For You), with the feed
/// continuing after it.
class ClipLinkScreen extends ConsumerStatefulWidget {
  const ClipLinkScreen({super.key, required this.id});
  final String id;

  @override
  ConsumerState<ClipLinkScreen> createState() => _ClipLinkScreenState();
}

class _ClipLinkScreenState extends ConsumerState<ClipLinkScreen> {
  ({String title, String body, bool retry})? _error;

  @override
  void initState() {
    super.initState();
    Future.microtask(_open);
  }

  Future<void> _open() async {
    if (_error != null) setState(() => _error = null);
    try {
      final clip = await ref.read(repositoryProvider).clip(widget.id);
      if (!mounted) return;
      ref.read(clipsFeedProvider(ClipTab.forYou).notifier).focus(clip);
      // The address keeps naming the clip (QA round 4 #22).
      context.go(Uri(path: '/clips', queryParameters: {'c': clip.id}).toString());
    } on NotFoundException {
      if (mounted) {
        setState(() => _error = (title: "This clip isn't available", body: 'It may have been removed. Swipe through other clips instead.', retry: false));
      }
    } catch (_) {
      if (mounted) setState(() => _error = (title: "Couldn't open the clip", body: 'Check your connection and try again.', retry: true));
    }
  }

  @override
  Widget build(BuildContext context) => _LinkOpener(error: _error, onRetry: _open);
}

/// Route /i/:code: remembers the invite and opens the Invite screen, which claims it
/// (or asks a guest to sign in first).
String inviteLinkRedirect(String code) => '/invite?code=${Uri.encodeQueryComponent(code)}';

/// The invite code in an opened link (/i/<code> or /invite?code=), kept on the device
/// at once: before onboarding too, so it survives the first run.
void rememberInviteFromLink(Ref ref, Uri uri) {
  final segs = uri.pathSegments;
  final raw = segs.length == 2 && segs.first == 'i' ? segs[1] : (uri.path == '/invite' ? uri.queryParameters['code'] : null);
  if (raw == null) return;
  final code = normalizeInviteCode(raw);
  if (code == null || ref.read(pendingInviteProvider)?.code == code) return;
  ref.read(pendingInviteProvider.notifier).set(code);
}
