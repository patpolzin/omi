import 'package:flutter/material.dart';

import 'package:omi/ui/omi_tokens.dart';

/// The cutstone record materials: a stone page, glass cards laid on it, and the turquoise and
/// lapis gem that marks the one thing to press.
///
/// | Need | Use |
/// |---|---|
/// | A root page on stone (Home, a conversation, Memories, Review, Settings, chat) | `OmiBackdrop(child:)` around the scaffold body; it paints the page colour first |
/// | A card on that stone | `OmiGlass(child:)`, or `OmiGlass.decoration()` where a widget takes a decoration |
/// | The primary action | `OmiButton` (primary already wears the gem); a custom control uses `OmiGem.decoration()` |
/// | The selected tab's underline | `OmiAccentBar` |
/// | An icon in a row (settings, a conversation's kind) | `OmiIconTile` |

const _slate = AssetImage('assets/images/stone_slate.jpg');
const _limestone = AssetImage('assets/images/stone_limestone.jpg');

/// Paints the page colour, then slate (dark) or limestone (light) over it, then [child].
///
/// The stone is decoration: it carries no meaning and is skipped by screen readers. The page
/// colour shows until the image has decoded, so the first frame matches the theme.
class OmiBackdrop extends StatelessWidget {
  const OmiBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: OmiColors.surface0,
        image: DecorationImage(
          image: OmiColors.isDark ? _slate : _limestone,
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
        ),
      ),
      child: child,
    );
  }
}

/// A card of frosted glass on stone: a nearly opaque fill so text keeps full contrast, a lit top
/// edge fading to a shadowed bottom edge, and a soft drop shadow. [glow] rings it in a colour (a
/// selected or "yours" card).
class OmiGlass extends StatelessWidget {
  const OmiGlass({
    super.key,
    required this.child,
    this.radius = OmiStone.cardRadius,
    this.padding,
    this.glow,
    this.fill,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final Color? glow;

  /// Overrides [OmiColors.glassFill] (a tinted bubble, a pressed card).
  final Color? fill;

  /// Fill, radius and shadow of a glass card, for widgets that take a [BoxDecoration]. The lit
  /// edge comes from [OmiGlassEdge]; [OmiGlass] adds both.
  static BoxDecoration decoration({double radius = OmiStone.cardRadius, Color? glow, Color? fill}) => BoxDecoration(
        color: fill ?? OmiColors.glassFill,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(color: OmiColors.glassShadow, blurRadius: 18, offset: const Offset(0, 8)),
          if (glow != null) BoxShadow(color: glow.withValues(alpha: OmiColors.isDark ? 0.45 : 0.35), blurRadius: 16),
        ],
      );

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: decoration(radius: radius, glow: glow, fill: fill),
      child: OmiGlassEdge(
        radius: radius,
        glow: glow,
        child: padding == null ? child : Padding(padding: padding!, child: child),
      ),
    );
  }
}

/// The 1pt rim of a glass card: bright at the top where light catches it, dark at the bottom, or
/// solid [glow] when the card is lit.
class OmiGlassEdge extends StatelessWidget {
  const OmiGlassEdge({super.key, required this.child, this.radius = OmiStone.cardRadius, this.glow});

  final Widget child;
  final double radius;
  final Color? glow;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      foregroundPainter: _EdgePainter(
        radius: radius,
        top: glow ?? OmiColors.glassEdge,
        bottom: glow?.withValues(alpha: 0.6) ?? OmiColors.glassEdgeLow,
      ),
      child: child,
    );
  }
}

class _EdgePainter extends CustomPainter {
  _EdgePainter({required this.radius, required this.top, required this.bottom});

  final double radius;
  final Color top;
  final Color bottom;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [top, bottom],
      ).createShader(rect);
    canvas.drawRRect(RRect.fromRectAndRadius(rect.deflate(0.5), Radius.circular(radius)), paint);
  }

  @override
  bool shouldRepaint(_EdgePainter old) => old.radius != radius || old.top != top || old.bottom != bottom;
}

/// Sizes shared by the stone materials.
abstract final class OmiStone {
  /// Cards on stone are rounder than list cards: they read as polished pieces.
  static const double cardRadius = 22;
}

/// The cutstone gem: turquoise and lapis marble from the app icon, with a gloss and a glow.
abstract final class OmiGem {
  static const image = AssetImage('assets/images/cutstone_gem.jpg');

  /// Text and icons on the gem. Always white: the decoration darkens the stone enough for 4.5:1.
  static const Color foreground = Colors.white;

  /// The gem from turquoise to lapis, for lines and rings too thin to show marble.
  static LinearGradient get gradient => LinearGradient(colors: [OmiColors.accent, OmiColors.lapis]);

  /// The glow under a lit gem control.
  static BoxShadow glow({double blur = 18}) => BoxShadow(
        color: const Color(0xFF3EDBD0).withValues(alpha: OmiColors.isDark ? 0.38 : 0.30),
        blurRadius: blur,
      );

  static BoxDecoration decoration({BorderRadius borderRadius = OmiRadius.pillAll, bool glow = true}) => BoxDecoration(
        color: OmiColors.lapis, // until the marble has decoded
        borderRadius: borderRadius,
        image: const DecorationImage(
          image: image,
          fit: BoxFit.cover,
          // Multiplying by grey takes the brightest turquoise down far enough for white text.
          colorFilter: ColorFilter.mode(Color(0xFFA8A8A8), BlendMode.multiply),
        ),
        boxShadow: glow ? [OmiGem.glow()] : null,
      );

  /// The polish on top of the marble: a soft highlight across the upper half.
  static BoxDecoration gloss({BorderRadius borderRadius = OmiRadius.pillAll}) => BoxDecoration(
        borderRadius: borderRadius,
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x40FFFFFF), Color(0x00FFFFFF), Color(0x00000000), Color(0x33000000)],
          stops: [0, 0.45, 0.55, 1],
        ),
        border: Border.all(color: const Color(0x40FFFFFF)),
      );

  /// Shadow that keeps white text on the gem readable over its brightest veins.
  static const List<Shadow> textShadow = [Shadow(color: Color(0x99000000), blurRadius: 4, offset: Offset(0, 1))];
}

/// [OmiAccentBar] as a [TabBar] indicator: a rounded gem gradient bar along the tab's bottom edge.
class OmiAccentUnderline extends Decoration {
  const OmiAccentUnderline({this.height = 3});

  final double height;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) => _OmiAccentUnderlinePainter(height);
}

class _OmiAccentUnderlinePainter extends BoxPainter {
  _OmiAccentUnderlinePainter(this.height);

  final double height;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null) return;
    final rect = Rect.fromLTWH(offset.dx, offset.dy + size.height - height, size.width, height);
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(height / 2));
    canvas.drawRRect(
      rrect.inflate(1),
      Paint()
        ..color = OmiPalette.dark.accent.withValues(alpha: 0.35)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    canvas.drawRRect(rrect, Paint()..shader = OmiGem.gradient.createShader(rect));
  }
}

/// A thin turquoise-to-lapis bar with a glow: the selected tab's underline.
class OmiAccentBar extends StatelessWidget {
  const OmiAccentBar({super.key, this.width, this.height = 4});

  final double? width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: OmiRadius.pillAll,
        gradient: OmiGem.gradient,
        boxShadow: [OmiGem.glow(blur: 10)],
      ),
    );
  }
}

/// An icon on a small rounded tile of stone-glass, as rows in the references carry them.
class OmiIconTile extends StatelessWidget {
  const OmiIconTile({super.key, required this.child, this.size = 40, this.color});

  /// Usually an [Icon]; its size and colour come from the tile unless it sets them.
  final Widget child;
  final double size;

  /// Icon colour; defaults to [OmiColors.textPrimary].
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final radius = size * 0.3;
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: OmiColors.isDark ? OmiColors.surface2 : OmiColors.surface1,
          borderRadius: BorderRadius.circular(radius),
          boxShadow: [
            BoxShadow(color: OmiColors.glassShadow.withValues(alpha: 0.35), blurRadius: 6, offset: const Offset(0, 2)),
          ],
        ),
        child: OmiGlassEdge(
          radius: radius,
          child: Center(
            child: IconTheme.merge(
              data: IconThemeData(size: size * 0.5, color: color ?? OmiColors.textPrimary),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// The cutstone record mark (the stone C from the app icon), for headers such as chat.
class OmiMark extends StatelessWidget {
  const OmiMark({super.key, this.size = 36});

  final double size;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Image.asset('assets/images/cutstone_mark.png',
          width: size, height: size, filterQuality: FilterQuality.medium),
    );
  }
}

/// A whole page on stone: [OmiBackdrop] behind [child], with the page's scaffold and app bar made
/// clear so the stone shows. `omiPageRoute` wraps every pushed page in it, and the app wraps its
/// first screen; a page does not add it itself. Because it is opaque, a page sliding in over
/// another still hides the one below.
class OmiStonePage extends StatelessWidget {
  const OmiStonePage({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return OmiBackdrop(
      child: Theme(
        data: theme.copyWith(
          scaffoldBackgroundColor: Colors.transparent,
          appBarTheme: theme.appBarTheme.copyWith(backgroundColor: Colors.transparent),
        ),
        child: child,
      ),
    );
  }
}
