import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/pages/shared/scaffold/widgets/page_scaffold.dart';
import 'package:beecount/providers/theme_providers.dart';
import 'package:beecount/styles/header_skins.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('毛玻璃组 10 款：id 唯一、自带三色、绑定主题色并归入毛玻璃分组', () {
    expect(kGlassSkins, hasLength(10));
    expect(kGlassSkins.map((s) => s.id).toSet(), hasLength(10));
    expect(kGlassSkins.map((s) => s.glassPalette!.main).toSet(), hasLength(10));
    for (final s in kGlassSkins) {
      expect(s.group, HeaderSkinGroup.frosted, reason: s.id);
      expect(s.isAnimated, isFalse, reason: s.id);
      expect(s.glassPalette, isNotNull, reason: s.id);
      expect(s.boundPrimary, s.glassPalette!.main, reason: s.id);
      expect(s.hasFixedPalette, isTrue, reason: s.id);
      expect(s.pageBuilder, isNotNull, reason: s.id);
      expect(kHeaderSkins.contains(s), isTrue, reason: s.id);
      expect(kVisibleHeaderSkins.contains(s), isTrue, reason: s.id);
    }
    expect(kHeaderSkinGroupOrder, contains(HeaderSkinGroup.frosted));
  });

  test('毛玻璃材质取色：亮色浅底深字，暗色深底浅字；普通皮肤返回 null', () {
    final p = kGlassSkins[8].glassPalette!; // 芥末黄
    expect(kGlassSkins[8].id, 'glass_mustard');
    expect(p.main, const Color(0xFFB8933A));
    expect(p.light, const Color(0xFFF2E7C6));
    expect(p.dark, const Color(0xFF43340F));

    final light = glassMaterialTint(p, false);
    expect(light.surface, p.light);
    expect(light.ink, Color.lerp(p.dark, const Color(0xFF000000), .10));
    expect(light.ink, isNot(p.dark));

    final dark = glassMaterialTint(p, true);
    expect(dark.surface, Color.lerp(p.dark, p.light, .12));
    expect(dark.ink, p.light);

    expect(glassMaterialTintOf('glass_mustard', false)!.surface, p.light);
    expect(glassMaterialTintOf('aurora', false), isNull);
    expect(glassMaterialTintOf('anniversary', true), isNull);
    expect(glassMaterialTintOf(kHeaderSkinNone, false), isNull);
    expect(glassMaterialTintOf(null, false), isNull);
  });

  test('材质默认值改为 65% / 8，tint 替换卡片底色与文字色，无 tint 保持原样', () {
    expect(BeePageMaterial.defaultOpacity, .65);
    expect(BeePageMaterial.defaultBlur, 8);
    final p = kGlassSkins[8].glassPalette!;
    final tint = glassMaterialTint(p, false);
    final light = BeePageMaterial.theme(ThemeData.light(useMaterial3: true),
        tint: tint);
    final cards = BeeCardTheme.ofTheme(light);
    expect(cards.surface, p.light.withValues(alpha: .65));
    expect(light.colorScheme.onSurface, tint.ink);
    expect(light.textTheme.bodyMedium!.color, tint.ink);
    expect(light.textTheme.titleLarge!.color, tint.ink);
    expect(cards.divider, tint.divider);
    expect(cards.soft, tint.soft);

    final darkTint = glassMaterialTint(p, true);
    final dark = BeePageMaterial.theme(ThemeData.dark(useMaterial3: true),
        tint: darkTint);
    expect(BeeCardTheme.ofTheme(dark).surface,
        Color.lerp(p.dark, p.light, .12)!.withValues(alpha: .65));
    expect(dark.colorScheme.onSurface, p.light);

    final plain = BeePageMaterial.theme(ThemeData.light(useMaterial3: true));
    expect(BeeCardTheme.ofTheme(plain).surface,
        Colors.white.withValues(alpha: .65));
  });

  for (final dark in [false, true]) {
    testWidgets('毛玻璃皮肤：整页色带生效，卡片底色取配色浅色/深色，默认 65% dark=$dark',
        (t) async {
      final skin = kGlassSkins[8];
      final palette = skin.glassPalette!;
      final c = ProviderContainer(overrides: [
        headerSkinsEnabledProvider.overrideWith((_) => true),
        headerSkinProvider.overrideWith((_) => skin.id),
      ]);
      addTearDown(c.dispose);
      BeeCardTheme? captured;
      Color? capturedOnSurface;
      await t.pumpWidget(UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
              theme: beeTheme(
                  brightness: dark ? Brightness.dark : Brightness.light),
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: V4PageScaffold(
                  body: Builder(builder: (context) {
                captured = BeeCardTheme.of(context);
                capturedOnSurface = Theme.of(context).colorScheme.onSurface;
                return const SizedBox.expand();
              })))));
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      final artwork = t.widget<HeaderSkinPageArtwork>(
          find.byType(HeaderSkinPageArtwork));
      expect(artwork.skin.id, 'glass_mustard');
      final baseSurface = dark
          ? Color.lerp(palette.dark, palette.light, .12)!
          : palette.light;
      expect(captured!.surface, baseSurface.withValues(alpha: .65));
      expect(capturedOnSurface, glassMaterialTint(palette, dark).ink);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('非毛玻璃皮肤不注入取色：卡片仍为白色 65%', (t) async {
    final c = ProviderContainer(overrides: [
      headerSkinsEnabledProvider.overrideWith((_) => true),
      headerSkinProvider.overrideWith((_) => 'aurora'),
    ]);
    addTearDown(c.dispose);
    BeeCardTheme? captured;
    await t.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
            theme: beeTheme(brightness: Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: V4PageScaffold(
                body: Builder(builder: (context) {
              captured = BeeCardTheme.of(context);
              return const SizedBox.expand();
            })))));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(captured!.surface, Colors.white.withValues(alpha: .65));
    expect(t.takeException(), isNull);
  });
}
