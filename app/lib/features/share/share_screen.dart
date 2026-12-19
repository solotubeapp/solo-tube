import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/events.dart';
import '../../core/growth.dart';
import '../../core/platform/web_files.dart';
import '../../models/growth.dart';
import '../../theme/colors.dart';
import '../../widgets/tap_target.dart';
import 'share_card.dart';
import '../../core/platform/app_platform.dart';

/// Opens the Share screen for a card (design: ShareCard): the story image with a
/// short link and QR code, dark or light, shared as an image, saved, or as a link.
Future<void> showShareCard(BuildContext context, ShareCardData data) {
  HapticFeedback.selectionClick();
  return Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => ShareCardScreen(data: data)));
}

/// Renders the card inside [boundary] as a PNG (1080 × 1920).
Future<Uint8List> renderCardPng(RenderRepaintBoundary boundary) async {
  final image = await boundary.toImage(pixelRatio: ShareCard.pixelRatio);
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return bytes!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// Makes the card's PNG; a test can swap in one that fails (a device out of memory).
final cardPngRendererProvider = Provider<Future<Uint8List> Function(RenderRepaintBoundary)>((ref) => renderCardPng);

class ShareCardScreen extends ConsumerStatefulWidget {
  const ShareCardScreen({super.key, required this.data});
  final ShareCardData data;

  @override
  ConsumerState<ShareCardScreen> createState() => _ShareCardScreenState();
}

class _ShareCardScreenState extends ConsumerState<ShareCardScreen> {
  final _card = GlobalKey();
  Brightness _look = Brightness.dark;
  bool _busy = false;

  /// The PNG of the card as shown, made ahead of the tap: browsers only open the
  /// share sheet straight from a tap, not after a slow render.
  Future<Uint8List?>? _png;
  Timer? _renderSoon;

  @override
  void dispose() {
    _renderSoon?.cancel();
    super.dispose();
  }

  ShareCardTheme get _theme => ref.read(seasonalShareCardThemeProvider)(_look) ?? ShareCardTheme.standard(_look);

  /// Renders the card again once it has settled (link resolved, thumbnail loaded).
  void _scheduleRender() {
    _png = null;
    _renderSoon?.cancel();
    _renderSoon = Timer(const Duration(milliseconds: 600), () {
      if (mounted) _png = _render();
    });
  }

  Future<Uint8List?> _render() async {
    final boundary = _card.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return null;
    try {
      return await ref.read(cardPngRendererProvider)(boundary);
    } catch (_) {
      return null;
    }
  }

  /// The image to share: rendered now in the app (the thumbnail may have loaded
  /// since), the one made ahead in a browser.
  Future<Uint8List?> _image() => AppPlatform.isWeb ? (_png ??= _render()) : _render();

  void _log(String action) =>
      ref.read(eventsProvider).log('share_card', surface: widget.data.kind, props: {'action': action, 'look': _look.name, 'short': _url?.short ?? false});

  ShareUrl? get _url => ref.read(shareUrlProvider(widget.data.target)).value;

  /// The Dark / Light switch above the Share / Save image / Copy link row: messages
  /// float above both, never over them (QA round 4 #20: over the switch, it
  /// couldn't be used while the message showed).
  final _controls = GlobalKey();

  void _toast(String text) {
    if (!mounted) return;
    final box = _controls.currentContext?.findRenderObject() as RenderBox?;
    final screen = MediaQuery.sizeOf(context).height;
    final above = box == null || !box.hasSize ? 16.0 : screen - box.localToGlobal(Offset.zero).dy + 8;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), margin: EdgeInsets.fromLTRB(16, 0, 16, above)));
  }

  /// Copying failed, but the link is what the learner wanted: show it under the
  /// buttons, selectable, instead of a message over the card's QR code (QA round 6
  /// iPhone: "Couldn't copy" covered the QR and the "Hear it in the video" link).
  String? _linkNote;

  void _showLink(String note) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    setState(() => _linkNote = note);
  }

  Future<bool> _copyLink() async {
    final url = _url;
    if (url == null) return false;
    try {
      await Clipboard.setData(ClipboardData(text: url.url));
      if (_linkNote != null && mounted) setState(() => _linkNote = null);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _run(String action, Future<void> Function() body) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await body();
      _log(action);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The image and the link through the system share sheet (Instagram, Facebook,
  /// Zalo, Messages ... are there). In a browser that cannot share files, the link
  /// is copied instead.
  Future<void> _share(Rect? origin) => _run('share', () async {
    final url = _url;
    final png = await _image();
    final text = url == null ? widget.data.shareText : '${widget.data.shareText} ${url.url}';
    if (png != null) {
      if (AppPlatform.isWeb) {
        if (await webShareFile(bytes: png, name: widget.data.fileName, mime: 'image/png', title: widget.data.title, text: text)) return;
      } else {
        try {
          await SharePlus.instance.share(
            ShareParams(
              files: [XFile.fromData(png, mimeType: 'image/png', name: widget.data.fileName)],
              fileNameOverrides: [widget.data.fileName],
              text: text,
              subject: widget.data.title,
              sharePositionOrigin: origin,
            ),
          );
          return;
        } catch (_) {
          // No share sheet: copy the link below.
        }
      }
    }
    if (await _copyLink()) {
      _toast('Link copied. Save the image to post it as a story.');
    } else {
      _showLink("Couldn't share or copy the link on this device.");
    }
  });

  /// The picture alone: downloaded in a browser, through the share sheet (Save
  /// Image, Files ...) in the app.
  Future<void> _save(Rect? origin) => _run('save', () async {
    final png = await _image();
    if (png == null) return _toast("Couldn't make the image. Try again.");
    if (AppPlatform.isWeb) {
      _toast(webDownload(png, name: widget.data.fileName, mime: 'image/png') ? 'Image downloaded' : "Couldn't download the image.");
      return;
    }
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile.fromData(png, mimeType: 'image/png', name: widget.data.fileName)],
          fileNameOverrides: [widget.data.fileName],
          sharePositionOrigin: origin,
        ),
      );
    } catch (_) {
      _toast("Couldn't save the image on this device.");
    }
  });

  Future<void> _copy() => _run('copy', () async {
    if (await _copyLink()) {
      _toast('Link copied');
    } else {
      _showLink("Couldn't copy the link on this device.");
    }
  });

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final url = ref.watch(shareUrlProvider(widget.data.target));
    ref.listen(shareUrlProvider(widget.data.target), (_, _) => _scheduleRender());
    ref.watch(seasonalShareCardThemeProvider);
    final theme = _theme;
    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 10, 8, 0), // same inset as every page header
              child: Row(
                children: [
                  IconButton(onPressed: () => Navigator.of(context).pop(), icon: const Icon(Icons.close_rounded, size: 24), tooltip: 'Close'),
                  const Expanded(
                    child: Text('Share', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: EdgeInsets.fromLTRB(24, 8, 24, 12 - _LookPicker.overhang(context)),
                child: Center(
                  child: AspectRatio(
                    aspectRatio: ShareCard.logicalSize.aspectRatio,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(22),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: p.isDark ? 0.5 : 0.18),
                            blurRadius: 40,
                            offset: const Offset(0, 16),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(22),
                        child: FittedBox(
                          child: RepaintBoundary(
                            key: _card,
                            child: ShareCard(data: widget.data, theme: theme, url: url.value),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            _LookPicker(
              key: _controls,
              value: _look,
              onChanged: (b) {
                HapticFeedback.selectionClick();
                setState(() => _look = b);
                _scheduleRender();
              },
            ),
            SizedBox(height: 14 - _LookPicker.overhang(context)),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Row(
                children: [
                  _Action(icon: Icons.ios_share_rounded, label: 'Share', enabled: url.hasValue && !_busy, onTap: _share),
                  _Action(icon: Icons.download_rounded, label: 'Save image', enabled: url.hasValue && !_busy, onTap: _save),
                  _Action(icon: Icons.link_rounded, label: 'Copy link', enabled: url.hasValue && !_busy, onTap: (_) => _copy()),
                ],
              ),
            ),
            if (_linkNote != null && url.value != null)
              Padding(
                key: const ValueKey('share-link-note'),
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                child: Semantics(
                  liveRegion: true,
                  child: Column(
                    children: [
                      Text('$_linkNote Copy it from here:', textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: p.muted)),
                      const SizedBox(height: 4),
                      SelectableText(
                        url.value!.url,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.text),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _LookPicker extends StatelessWidget {
  const _LookPicker({super.key, required this.value, required this.onChanged});
  final Brightness value;
  final ValueChanged<Brightness> onChanged;

  /// The switch is 44 px to look at; on Android its options answer taps over 48
  /// (QA round 4 #21), reaching this far past it above and below.
  static double overhang(BuildContext context) => math.max(0, (minTapTarget(context) - 44) / 2);

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final out = overhang(context);
    Widget option(Brightness b, String label) {
      final on = value == b;
      return Semantics(
        button: true,
        selected: on,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onChanged(b),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 4 + out),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              alignment: Alignment.center,
              decoration: BoxDecoration(color: on ? p.primaryFill : Colors.transparent, borderRadius: BorderRadius.circular(18)),
              child: Text(
                label,
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: on ? p.primaryInk : p.muted),
              ),
            ),
          ),
        ),
      );
    }

    return Stack(
      children: [
        Positioned.fill(
          top: out,
          bottom: out,
          child: DecoratedBox(
            decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(22)),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [option(Brightness.dark, 'Dark'), option(Brightness.light, 'Light')]),
        ),
      ],
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({required this.icon, required this.label, required this.enabled, required this.onTap});
  final IconData icon;
  final String label;
  final bool enabled;
  final void Function(Rect? origin) onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Expanded(
      child: Semantics(
        button: true,
        enabled: enabled,
        label: label,
        excludeSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: enabled
              ? () {
                  final box = context.findRenderObject() as RenderBox?;
                  onTap(box == null ? null : box.localToGlobal(Offset.zero) & box.size);
                }
              : null,
          child: Opacity(
            opacity: enabled ? 1 : 0.45,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: p.raised, shape: BoxShape.circle),
                    child: Icon(icon, color: p.text, size: 22),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    label,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.text),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
