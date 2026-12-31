// v49：记账页录入的优惠（实付 19 + 优惠 1）在详情页自动显示「优惠 -¥1.00（原价 ¥20.00）」。
import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/pages/transaction/transaction_detail_page.dart';
import 'package:beecount/providers.dart';
import 'package:beecount/services/attachment_service.dart';
import 'package:beecount_business_ui/transaction_detail.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late BeeDatabase db;
  late LocalRepository repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'auto_sync': false});
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    repo = LocalRepository(db);
    await db.customStatement(
        "INSERT INTO ledgers(id,name,currency) VALUES(1,'生活','CNY')");
    await db.customStatement(
        "INSERT INTO categories(id,name,kind,level,parent_id) VALUES(1,'餐饮','expense',1,NULL)");
    await db.customStatement(
        "INSERT INTO transactions(id,ledger_id,type,amount,category_id,happened_at,currency_code,native_amount,discount_amount,sync_id) "
        "VALUES(1,1,'expense',19,1,?, 'CNY', 19, 1, 'tx-discount-1')",
        [DateTime(2026, 12, 27, 12).millisecondsSinceEpoch ~/ 1000]);
  });

  tearDown(() async => db.close());

  testWidgets('详情页显示优惠 -¥1.00（原价 ¥20.00）', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(398, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        repositoryProvider.overrideWithValue(repo),
        currentLedgerIdProvider.overrideWith((ref) => 1),
        attachmentServiceProvider.overrideWith((ref) => AttachmentService(ref)),
        currencyPickerRatesProvider
            .overrideWith((ref, base) => Stream.value(<String, double>{})),
      ],
      child: MaterialApp(
        theme: beeTheme(),
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const TransactionDetailPage(transactionId: 1, ledgerId: 1),
      ),
    ));
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 30));
      if (find.byType(BeeTransactionDetail).evaluate().isNotEmpty) break;
    }
    await tester.pumpAndSettle();

    expect(find.byType(BeeTransactionDetail), findsOneWidget);
    expect(find.text('优惠'), findsWidgets);
    expect(find.text('-¥1.00（原价 ¥20.00）'), findsOneWidget);

    // v49.1：详情优惠弹层明确提示「填 0 清空优惠后实付恢复原价」，与编辑页
    // 「实付不变、只清优惠」的口径差异在 UI 上说明清楚。
    await tester.tap(find.text('-¥1.00（原价 ¥20.00）'));
    await tester.pumpAndSettle();
    expect(find.textContaining('填 0 清空优惠后实付恢复原价 20.00'), findsOneWidget);
    expect(find.text('优惠金额（填 0 清空优惠，实付恢复原价）'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });
}
