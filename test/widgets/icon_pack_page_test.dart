import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/pages/settings/appearance_settings_page.dart';
import 'package:beecount/pages/settings/icon_pack_page.dart';
import 'package:beecount/providers.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late BeeDatabase db;
  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues(
        {'auto_sync': false, 'baseCurrency': 'CNY'});
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    await db.customStatement(
        "INSERT INTO ledgers(id,name,currency) VALUES(1,'图标包页','CNY')");
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      repositoryProvider.overrideWithValue(LocalRepository(db)),
    ]);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> mount(WidgetTester t, Widget home) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(398, 844);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: beeTheme(),
        locale: const Locale('zh'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: home,
      ),
    ));
    await t.pumpAndSettle();
  }

  testWidgets('图标包页三行入口与空撤销态', (t) async {
    await mount(t, const IconPackPage());
    final l = AppLocalizations.of(t.element(find.byType(IconPackPage)));
    expect(find.text(l.iconPackImport), findsOneWidget);
    expect(find.text(l.iconPackExport), findsOneWidget);
    expect(find.text(l.iconPackUndo), findsOneWidget);
    expect(find.text(l.iconPackUndoEmpty), findsOneWidget);
    final undoRow = t.widget<BeeMenuRow>(find.widgetWithText(BeeMenuRow, l.iconPackUndo));
    expect(undoRow.onTap, isNull);
    expect(t.takeException(), isNull);
  });

  testWidgets('外观设置显示图标包入口并可进入图标包页', (t) async {
    await mount(t, const AppearanceSettingsPage());
    final l = AppLocalizations.of(t.element(find.byType(AppearanceSettingsPage)));
    final scroll = t.widget<ListView>(find.byType(ListView).first).controller!;
    await t.scrollUntilVisible(find.text(l.iconPackTitle), 160,
        scrollable: find.byType(Scrollable).first);
    await t.ensureVisible(find.text(l.iconPackTitle));
    await t.pumpAndSettle();
    await t.tap(find.text(l.iconPackTitle));
    await t.pumpAndSettle();
    expect(find.byType(IconPackPage), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
