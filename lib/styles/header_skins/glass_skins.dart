part of '../header_skins.dart';

/// 毛玻璃皮肤自带三色：主色（强调 / 色带）、浅色（亮色卡片基色）、深色（暗部 / 文字）。
@immutable
class GlassSkinPalette {
  const GlassSkinPalette(
      {required this.main, required this.light, required this.dark});
  final Color main;
  final Color light;
  final Color dark;
}

const _kGlassWhite = Color(0xFFFFFFFF);
const _kGlassBlack = Color(0xFF000000);

const _kGlassDuskBlue = GlassSkinPalette(
    main: Color(0xFF4F6D8E), light: Color(0xFFDDE6F2), dark: Color(0xFF1F2E45));
const _kGlassMossGreen = GlassSkinPalette(
    main: Color(0xFF5C7A5E), light: Color(0xFFDCE7D5), dark: Color(0xFF243528));
const _kGlassTerracotta = GlassSkinPalette(
    main: Color(0xFFC1704A), light: Color(0xFFF7E3D2), dark: Color(0xFF5A2E1A));
const _kGlassLavender = GlassSkinPalette(
    main: Color(0xFF7B6BA6), light: Color(0xFFE5E0F2), dark: Color(0xFF342A52));
const _kGlassPineInk = GlassSkinPalette(
    main: Color(0xFF3E7A78), light: Color(0xFFD6E9E6), dark: Color(0xFF163836));
const _kGlassChestnut = GlassSkinPalette(
    main: Color(0xFF9A6B45), light: Color(0xFFEFE0CB), dark: Color(0xFF402514));
const _kGlassCoralPink = GlassSkinPalette(
    main: Color(0xFFD4747A), light: Color(0xFFFBE0E0), dark: Color(0xFF5E2830));
const _kGlassSteelGrey = GlassSkinPalette(
    main: Color(0xFF5A6E80), light: Color(0xFFDFE6EC), dark: Color(0xFF22303C));
const _kGlassMustard = GlassSkinPalette(
    main: Color(0xFFB8933A), light: Color(0xFFF2E7C6), dark: Color(0xFF43340F));
const _kGlassBerryRed = GlassSkinPalette(
    main: Color(0xFFA34A52), light: Color(0xFFF5DFDA), dark: Color(0xFF4A1A20));

/// 毛玻璃配色的卡片材质取色（样例：docs 里的 65% / 8 保守值）。
BeeMaterialTint glassMaterialTint(GlassSkinPalette p, bool dark) {
  if (dark) {
    return BeeMaterialTint(
      surface: Color.lerp(p.dark, p.light, .12)!,
      soft: p.light.withValues(alpha: .10),
      divider: p.light.withValues(alpha: .12),
      ink: p.light,
    );
  }
  final ink = Color.lerp(p.dark, _kGlassBlack, .10)!;
  return BeeMaterialTint(
    surface: p.light,
    soft: Color.lerp(p.light, _kGlassWhite, .35)!.withValues(alpha: .55),
    divider: ink.withValues(alpha: .09),
    ink: ink,
  );
}

/// 指定皮肤在给定亮度下的材质取色；普通皮肤返回 null（沿用白 / 深灰卡片）。
BeeMaterialTint? glassMaterialTintOf(String? skinId, bool dark) {
  final palette = skinId == null ? null : headerSkinById(skinId)?.glassPalette;
  return palette == null ? null : glassMaterialTint(palette, dark);
}

class _GlassSceneSpec {
  const _GlassSceneSpec(this.colors, this.stops);
  final List<Color> colors;
  final List<double> stops;
}

/// 四段斜切色带：亮色 浅 → 主 → 深 → 主；暗色 深 → 暗化主色 → 更暗。
_GlassSceneSpec _glassSceneSpec(GlassSkinPalette p, bool dark) {
  if (dark) {
    final top = Color.lerp(p.dark, _kGlassBlack, .34)!;
    final main = Color.lerp(p.main, p.dark, .55)!;
    final deep = Color.lerp(p.dark, _kGlassBlack, .20)!;
    final bottom = Color.lerp(p.main, p.dark, .42)!;
    return _GlassSceneSpec([
      top,
      top,
      Color.lerp(top, main, .5)!,
      main,
      main,
      Color.lerp(main, deep, .5)!,
      deep,
      deep,
      Color.lerp(deep, bottom, .5)!,
      bottom,
      bottom,
    ], const [0, .29, .308, .324, .462, .482, .50, .722, .74, .756, 1]);
  }
  final top = Color.lerp(p.light, _kGlassWhite, .30)!;
  final rise = Color.lerp(top, p.main, .35)!;
  final fall = Color.lerp(p.main, p.dark, .45)!;
  final bottom = Color.lerp(p.main, p.dark, .10)!;
  final riseBack = Color.lerp(p.dark, bottom, .40)!;
  return _GlassSceneSpec([
    top,
    top,
    rise,
    p.main,
    p.main,
    fall,
    p.dark,
    p.dark,
    riseBack,
    bottom,
    bottom,
  ], const [0, .29, .306, .322, .462, .482, .50, .722, .74, .756, 1]);
}

/// 整页背景：四段斜切色带，铺满页面（分界线相对水平约 7°）。
class _GlassBackdrop extends StatelessWidget {
  const _GlassBackdrop({required this.palette, required this.dark});
  final GlassSkinPalette palette;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final spec = _glassSceneSpec(palette, dark);
    return LayoutBuilder(builder: (_, box) {
      final w = box.maxWidth.isFinite && box.maxWidth > 0 ? box.maxWidth : 398.0;
      final h =
          box.maxHeight.isFinite && box.maxHeight > 0 ? box.maxHeight : 800.0;
      // 横向总偏移（alignment 单位）= 2 * tan(7°) * h / w ≈ .2456 * h / w。
      final dx = (.2456 * h / w).clamp(0.0, 1.6);
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment(-dx / 2, -1),
            end: Alignment(dx / 2, 1),
            colors: spec.colors,
            stops: spec.stops,
          ),
        ),
        child: const SizedBox.expand(),
      );
    });
  }
}

/// 皮肤选择页 / 皮肤调节页的缩略预览：色带背景 + 一张示例玻璃卡。
class _GlassSkinPreview extends StatelessWidget {
  const _GlassSkinPreview({required this.palette, required this.dark});
  final GlassSkinPalette palette;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final tint = glassMaterialTint(palette, dark);
    final border = dark
        ? palette.light.withValues(alpha: .20)
        : _kGlassWhite.withValues(alpha: .50);
    final ink = tint.ink;
    final accent = dark
        ? Color.lerp(palette.main, palette.light, .28)!
        : Color.lerp(palette.main, palette.dark, .18)!;
    final track = ink.withValues(alpha: .10);
    return ExcludeSemantics(
      child: LayoutBuilder(builder: (_, box) {
        final w = box.maxWidth.isFinite && box.maxWidth > 0 ? box.maxWidth : 300.0;
        final h =
            box.maxHeight.isFinite && box.maxHeight > 0 ? box.maxHeight : 170.0;
        final pad = w * .10;
        final radius = (w * .075).clamp(8.0, 20.0);
        final cardH = (h - pad * 1.6).clamp(0.0, double.infinity);
        final cardW = (w - pad * 2).clamp(0.0, double.infinity);
        final inner = cardH * .16;
        final contentH = (cardH - inner * 2).clamp(0.0, double.infinity);
        final contentW = (cardW - inner * 2).clamp(0.0, double.infinity);
        // 尺寸全部按可用高度等比缩放，缩略图/窄条预览都不会溢出。
        final dot = (contentH * .30).clamp(0.0, contentW * .22);
        final edge = contentH * .08;
        final line = contentH * .08;
        final big = contentH * .16;
        Widget bar(double width, double height, Color color) => Container(
            width: width,
            height: height,
            decoration: BoxDecoration(
                color: color, borderRadius: BorderRadius.circular(height / 2)));
        final dotBox = Container(
            width: dot,
            height: dot,
            decoration: BoxDecoration(
                color: ink.withValues(alpha: .14),
                borderRadius: BorderRadius.circular(dot * .34)));
        return Stack(fit: StackFit.expand, children: [
          _GlassBackdrop(palette: palette, dark: dark),
          Positioned(
            left: pad,
            right: pad,
            top: pad * .85,
            bottom: pad * .75,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: tint.surface.withValues(alpha: .68),
                borderRadius: BorderRadius.circular(radius),
                border: Border.all(color: border, width: 1),
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withValues(alpha: dark ? .32 : .18),
                      blurRadius: radius * .9,
                      offset: Offset(0, radius * .35)),
                ],
              ),
              child: Padding(
                padding: EdgeInsets.all(inner),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(children: [
                      dotBox,
                      SizedBox(width: contentW * .05),
                      bar(contentW * .24, line, ink.withValues(alpha: .82)),
                    ]),
                    bar(contentW * .44, big, ink.withValues(alpha: .88)),
                    bar(contentW * .30, edge, ink.withValues(alpha: .42)),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(edge),
                      child: ColoredBox(
                        color: track,
                        child: SizedBox(
                          height: edge,
                          child: Row(children: [
                            Expanded(
                                flex: 62,
                                child: ColoredBox(color: accent)),
                            const Expanded(
                                flex: 38, child: SizedBox.shrink()),
                          ]),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ]);
      }),
    );
  }
}

HeaderSkin _glassSkin(
        String id,
        GlassSkinPalette palette,
        String Function(AppLocalizations l) nameOf) =>
    HeaderSkin(
      id: id,
      group: HeaderSkinGroup.frosted,
      nameOf: nameOf,
      builder: (p, dark) => _GlassSkinPreview(palette: palette, dark: dark),
      pageBuilder: (p, dark) => _GlassBackdrop(palette: palette, dark: dark),
      boundPrimary: palette.main,
      glassPalette: palette,
    );

/// 毛玻璃皮肤组：10 款固定三色，按配色表 01–10 顺序。
final List<HeaderSkin> kGlassSkins = [
  _glassSkin(
      'glass_dusk_blue', _kGlassDuskBlue, (l) => l.headerSkinGlassDuskBlue),
  _glassSkin('glass_moss_green', _kGlassMossGreen,
      (l) => l.headerSkinGlassMossGreen),
  _glassSkin(
      'glass_terracotta', _kGlassTerracotta, (l) => l.headerSkinGlassTerracotta),
  _glassSkin('glass_lavender', _kGlassLavender, (l) => l.headerSkinGlassLavender),
  _glassSkin('glass_pine_ink', _kGlassPineInk, (l) => l.headerSkinGlassPineInk),
  _glassSkin('glass_chestnut', _kGlassChestnut, (l) => l.headerSkinGlassChestnut),
  _glassSkin(
      'glass_coral_pink', _kGlassCoralPink, (l) => l.headerSkinGlassCoralPink),
  _glassSkin(
      'glass_steel_grey', _kGlassSteelGrey, (l) => l.headerSkinGlassSteelGrey),
  _glassSkin('glass_mustard', _kGlassMustard, (l) => l.headerSkinGlassMustard),
  _glassSkin(
      'glass_berry_red', _kGlassBerryRed, (l) => l.headerSkinGlassBerryRed),
];
