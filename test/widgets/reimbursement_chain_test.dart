import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/pages/transaction/transaction_detail_page.dart';
import 'package:beecount/pages/transaction/transaction_editor_page.dart';
import 'package:beecount/providers.dart';
import 'package:beecount/services/transaction/reimburse_flow.dart';
import 'package:beecount/services/transaction/relation_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late BeeDatabase db;
  late LocalRepository repo;
  late int foodId;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'auto_sync': false});
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    repo = LocalRepository(db);
    await db.customStatement(
        "INSERT INTO ledgers (id, name, currency) VALUES (1, '日常生活', 'CNY')");
    foodId = await repo.createCategory(
        name: '餐饮', kind: 'expense', icon: 'restaurant', sortOrder: 0);
  });

  tearDown(() async => db.close());

  Future<void> open(WidgetTester tester, Widget page) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        repositoryProvider.overrideWithValue(repo),
        currentLedgerProvider.overrideWith(
            (ref) => repo.watchLedger(ref.watch(currentLedgerIdProvider))),
        beecountCloudProviderInstance.overrideWith((ref) async => null),
        accountFeatureEnabledProvider.overrideWith((ref) async => true),
        currencyPickerRatesProvider
            .overrideWith((ref, base) => Stream.value({'USD': 7.2})),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xfff8cc15))),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => Navigator.push(context,
                    MaterialPageRoute<void>(builder: (_) => page)),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  Future<({int txId, int receiptId, int slipId, int cardId, int wxId, DateTime now})>
      seedReimbursedExpense() async {
    final card = await repo.createAccount(
        ledgerId: 1, name: '平安银行信用卡', type: 'credit_card');
    final wx = await repo.createAccount(
        ledgerId: 1, name: '微信', type: 'ewallet');
    final now = DateTime.now();
    final txId = await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 13.7,
      categoryId: foodId,
      accountId: card,
      happenedAt: now,
      note: '超市',
    );
    await ReimburseFlow.applyFromEditor(repo,
        txId: txId, status: 2, received: 14, accountId: wx, date: now);
    final tx = (await repo.getTransactionById(txId))!;
    final sum = await SlipService.summary(repo, tx.slipId!);
    return (
      txId: txId,
      receiptId: sum.receipts.single.id,
      slipId: tx.slipId!,
      cardId: card,
      wxId: wx,
      now: now,
    );
  }

  void expectChain(WidgetTester tester, Key key, List<String> parts) {
    for (final part in parts) {
      expect(
          find.descendant(
              of: find.byKey(key),
              matching: find.textContaining(part, findRichText: true)),
          findsOneWidget,
          reason: '链路应包含「$part」');
    }
  }

  void chainTest(String name, Future<void> Function(WidgetTester) body) {
    testWidgets(name, (tester) async {
      try {
        await body(tester);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      }
    });
  }

  chainTest('编辑已报销支出：红框位显示链路，点击跳到已报销流水（报销收款详情）',
      (tester) async {
    final s = await seedReimbursedExpense();
    await open(
        tester,
        TransactionEditorPage(
          initialKind: 'expense',
          editingTransactionId: s.txId,
          initialCategoryId: foodId,
          initialAmount: 13.7,
          initialDate: s.now,
          initialNote: '超市',
          initialAccountId: s.cardId,
          initialExcludeFromStats: true,
          initialExcludeFromBudget: true,
          initialReimbursementStatus: 2,
          initialReimbursedAmount: 14,
        ));

    const key = ValueKey('recording-reimbursement-chain');
    expect(find.byKey(key), findsOneWidget);
    // 已落库的已报销支出：不再显示可编辑的「已收金额」行。
    expect(find.byKey(const ValueKey('recording-reimbursed-amount')),
        findsNothing);
    // 支出 13.7 实收 14 → 报销收款 13.7（本金）+ 报销补贴 0.3（进微信），链路显示收款本金。
    expectChain(tester, key, ['13.7', '报销收款', '报销 → 微信', '今天']);

    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();
    final detail = tester.widget<TransactionDetailPage>(
        find.byType(TransactionDetailPage));
    expect(detail.transactionId, s.receiptId);
    expect(tester.takeException(), isNull);
  });

  chainTest('编辑报销收款收入：下方显示原账单链路，点击跳回原支出流水', (tester) async {
    final s = await seedReimbursedExpense();
    final receipt = (await repo.getTransactionById(s.receiptId))!;
    await open(
        tester,
        TransactionEditorPage(
          initialKind: 'income',
          editingTransactionId: s.receiptId,
          initialCategoryId: receipt.categoryId,
          initialAmount: receipt.amount,
          initialDate: receipt.happenedAt,
          initialNote: receipt.note,
          initialAccountId: s.wxId,
          initialExcludeFromStats: true,
          initialExcludeFromBudget: true,
        ));

    const key = ValueKey('recording-origin-bill');
    expect(find.byKey(key), findsOneWidget);
    expectChain(tester, key, ['13.7', '原账单', '平安银行信用卡 → 报销', '今天']);

    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();
    final detail = tester.widget<TransactionDetailPage>(
        find.byType(TransactionDetailPage));
    expect(detail.transactionId, s.txId);
    expect(tester.takeException(), isNull);
  });

  chainTest('普通收入 / 新建已报销草稿：不显示链路，保留原有交互', (tester) async {
    // 普通收入编辑：没有原账单链路。
    final wageId =
        await repo.createCategory(name: '工资', kind: 'income', icon: 'payments');
    final now = DateTime.now();
    final incomeId = await repo.addTransaction(
        ledgerId: 1,
        type: 'income',
        amount: 500,
        categoryId: wageId,
        happenedAt: now,
        note: '月薪');
    await open(
        tester,
        TransactionEditorPage(
          initialKind: 'income',
          editingTransactionId: incomeId,
          initialCategoryId: wageId,
          initialAmount: 500,
          initialDate: now,
          initialNote: '月薪',
        ));
    expect(find.byKey(const ValueKey('recording-origin-bill')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
