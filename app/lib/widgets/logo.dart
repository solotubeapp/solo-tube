import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

/// "Caption lens" app icon (approved): green ring + caption bars on a graphite
/// squircle. Never recoloured, in light mode too.
const logoSvg = '''
<svg viewBox="0 0 100 100" xmlns="http://www.w3.org/2000/svg"><defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#2A2A2A"/><stop offset="1" stop-color="#0E0E0E"/></linearGradient><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#5CEB93"/><stop offset="1" stop-color="#11963F"/></linearGradient><radialGradient id="r" cx="0.5" cy="0.45" r="0.5"><stop offset="0" stop-color="#21CA59" stop-opacity="0.22"/><stop offset="1" stop-color="#21CA59" stop-opacity="0"/></radialGradient></defs><rect width="100" height="100" rx="22.5" fill="url(#bg)"/><rect width="100" height="100" rx="22.5" fill="url(#r)"/><rect x="0.6" y="0.6" width="98.8" height="98.8" rx="22" fill="none" stroke="#FFFFFF" stroke-opacity="0.10" stroke-width="1.2"/><circle cx="50" cy="50" r="27" fill="none" stroke="url(#g)" stroke-width="7.5"/><rect x="36" y="42.5" width="28" height="6.5" rx="3.25" fill="#FAFAFA"/><rect x="36" y="52.5" width="18" height="6.5" rx="3.25" fill="#F2D06B"/><path d="M30 33 A27 27 0 0 1 44 24" fill="none" stroke="#FFFFFF" stroke-opacity="0.55" stroke-width="2.2" stroke-linecap="round"/></svg>
''';

class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 30});
  final double size;

  @override
  Widget build(BuildContext context) =>
      SvgPicture.string(logoSvg, width: size, height: size, semanticsLabel: 'Solo Tube');
}

class LogoWordmark extends StatelessWidget {
  const LogoWordmark({super.key, this.size = 30, this.fontSize = 19});
  final double size, fontSize;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      AppLogo(size: size),
      SizedBox(width: size * 0.3),
      Text(
        'Solo Tube',
        style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w800, letterSpacing: -0.4),
      ),
    ],
  );
}
