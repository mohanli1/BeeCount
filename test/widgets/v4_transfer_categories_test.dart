import 'dart:io';

import 'package:beecount/cloud/sync_service.dart';
import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/l10n/app_localizations_zh.dart';
import 'package:beecount/pages/shared/resources/bindings/recording_category_icon.dart';
import 'package:beecount/pages/transaction/recording/bindings/amount_editor_sheet.dart';
import 'package:beecount/pages/transaction/recording/bindings/recording_save.dart';
import 'package:beecount/pages/transaction/transaction_detail_page.dart';
import 'package:beecount/pages/transaction/transaction_editor_page.dart';
import 'package:beecount/providers.dart';
import 'package:beecount/services/currency/exchange_rate_service.dart';
import 'package:beecount/services/data/seed_service.dart';
import 'package:beecount_business_ui/beecount_business_ui.dart';
import 'package:beecount_business_ui/transaction_detail.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:drift/drift.dart' as d;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class NoNetworkRates extends ExchangeRateService {
  int calls = 0;
  @override
  Future<RateFetchResult> fetch(String base) async {
    calls++;
    throw StateError('QA deliberately has no rate network');
  }
}

const transferCategoryNames = [
  '转账',
  '提现',
  '套现',
  '取款',
  '存款',
  '信用卡还款',
  '理财买入',
  '理财赎回',
];

const transferCategoryKeys = [
  'transfer',
  'withdraw',
  'cashout',
  'withdrawal',
  'deposit',
  'credit_card_repayment',
  'investment_buy',
  'investment_redeem',
];

const transferCategoryIcons = [
  'swap_horiz',
  'account_balance_wallet',
  'payments',
  'savings',
  'account_balance',
  'credit_card',
  'trending_up',
  'trending_down',
];

void transferCategoryTest(String name, Future<void> Function(WidgetTester) body) {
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

void main() {
  late BeeDatabase db;
  late LocalRepository repo;
  late int cnyFrom, cnyTo;
  late NoNetworkRates rates;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'auto_sync': false});
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    repo = LocalRepository(db);
    rates = NoNetworkRates();
    await db.customStatement(
        "INSERT INTO ledgers(id,name,currency)VALUES(1,'QA 人民币账本','CNY')");
    cnyFrom = await repo.createAccount(
        ledgerId: 1, name: 'QA 人民币现金', currency: 'CNY', initialBalance: 1000);
    cnyTo = await repo.createAccount(
        ledgerId: 1, name: 'QA 人民币银行', currency: 'CNY', initialBalance: 50);
  });
  tearDown(() async => db.close());

  Future<List<Category>> seedTransferCategories() async {
    final categories =
        await repo.getTransferCategories(l10n: AppLocalizationsZh());
    expect(categories, hasLength(8));
    return categories;
  }

  Category byName(List<Category> categories, String name) =>
      categories.singleWhere((category) => category.name == name);

  List<Override> overrides() => [
        repositoryProvider.overrideWithValue(repo),
        databaseProvider.overrideWithValue(db),
        currentLedgerProvider.overrideWith(
            (ref) => repo.watchLedger(ref.watch(currentLedgerIdProvider))),
        beecountCloudProviderInstance.overrideWith((ref) async => null),
        syncServiceProvider.overrideWithValue(LocalOnlySyncService()),
        exchangeRateServiceProvider.overrideWithValue(rates),
      ];

  Future<void> openEditor(WidgetTester tester,
      {Widget? page,
      Size size = const Size(398, 844),
      double scale = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
        overrides: overrides(),
        child: MaterialApp(
            theme: beeTheme(),
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!),
            home: Builder(
                builder: (context) => Scaffold(
                    body: TextButton(
                        onPressed: () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                                builder: (_) =>
                                    page ??
                                    const TransactionEditorPage(
                                        initialKind: 'transfer'))),
                        child: const Text('打开主记账')))))));
    await tester.tap(find.text('打开主记账'));
    await tester.pumpAndSettle();
  }

  Future<void> openDetail(WidgetTester tester, int transactionId) async {
    tester.view.physicalSize = const Size(398, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
        overrides: overrides(),
        child: MaterialApp(
            theme: beeTheme(),
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: TransactionDetailPage(
                transactionId: transactionId, ledgerId: 1))));
    await tester.pumpAndSettle();
  }

  Finder categoryTile(int id) =>
      find.byKey(ValueKey('transfer-category-$id'));

  RecordingCategoryTile tile(WidgetTester tester, int id) =>
      tester.widget<RecordingCategoryTile>(categoryTile(id));

  Future<void> pickCategory(WidgetTester tester, int id) async {
    final target = categoryTile(id);
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Finder pairRow(bool from) => find
      .descendant(
          of: find.byType(BeeTransferAccountPair),
          matching: find.byType(BeeMenuRow))
      .at(from ? 0 : 1);

  Future<void> select(WidgetTester tester, bool from, String name) async {
    await tester.ensureVisible(pairRow(from));
    await tester.pumpAndSettle();
    await tester.tap(pairRow(from));
    await tester.pumpAndSettle();
    await tester.tap(find.text(name).last);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(AmountEditorSheet), findsOneWidget);
  }

  Future<void> typeTen(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('recording-key-1')));
    await tester.tap(find.byKey(const ValueKey('recording-key-0')));
    await tester.pumpAndSettle();
  }

  group('转账分类数据层', () {
    test('seed 幂等创建 8 条内置转账分类，顺序、图标、确定性 syncId 正确', () async {
      final l = AppLocalizationsZh();
      await SeedService.createTransferCategory(db, l);
      await SeedService.createTransferCategory(db, l);

      final rows = await (db.select(db.categories)
            ..where((c) => c.kind.equals('transfer'))
            ..orderBy([
              (c) => d.OrderingTerm(expression: c.sortOrder),
              (c) => d.OrderingTerm(expression: c.id),
            ]))
          .get();
      expect(rows, hasLength(8));
      expect(rows.map((c) => c.name).toList(), transferCategoryNames);
      expect(rows.map((c) => c.sortOrder).toList(), [-1, 0, 1, 2, 3, 4, 5, 6]);
      expect(rows.map((c) => c.icon).toList(), transferCategoryIcons);
      expect(rows.map((c) => c.level), everyElement(1));
      expect(rows.map((c) => c.parentId), everyElement(isNull));
      expect(
          rows.map((c) => c.syncId).toList(),
          [
            for (final key in transferCategoryKeys)
              SeedService.deterministicCategorySyncId(
                  kind: 'transfer', level: 1, key: key),
          ]);
      // 幂等：再 seed 一次仍是 8 条。
      expect(
          (await db.select(db.categories).get())
              .where((c) => c.kind == 'transfer'),
          hasLength(8));
    });

    test('已有随机 syncId 的旧 legacy 只补 7 条，不重复 legacy；getTransferCategory 返回 legacy', () async {
      final l = AppLocalizationsZh();
      final oldLegacyId = await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              name: l.transferTitle,
              kind: 'transfer',
              icon: const d.Value('swap_horiz'),
              sortOrder: const d.Value(-1),
              level: const d.Value(1),
              syncId: const d.Value('legacy-random-sync-id'),
            ),
          );

      await SeedService.createTransferCategory(db, l);
      final all = await db.select(db.categories).get();
      final transfer = all.where((c) => c.kind == 'transfer').toList();
      expect(transfer, hasLength(8));
      expect(transfer.where((c) => c.sortOrder < 0).single.id, oldLegacyId);

      final legacy = await repo.getTransferCategory();
      expect(legacy.id, oldLegacyId);
      expect(legacy.sortOrder, -1);
      expect(legacy.name, '转账');
    });

    test('getTransferCategories 幂等补齐缺失分类并按 sortOrder、id 排序', () async {
      final l = AppLocalizationsZh();
      final first = await repo.getTransferCategories(l10n: l);
      expect(first, hasLength(8));
      expect(first.map((c) => c.name).toList(), transferCategoryNames);

      // 模拟部分同步/被删：删掉「套现」和「信用卡还款」后再取。
      final removed = [
        byName(first, '套现').id,
        byName(first, '信用卡还款').id,
      ];
      await (db.delete(db.categories)..where((c) => c.id.isIn(removed))).go();

      final second = await repo.getTransferCategories(l10n: l);
      expect(second, hasLength(8));
      expect(second.map((c) => c.name).toList(), transferCategoryNames);
      expect(second.map((c) => c.sortOrder).toList(), [-1, 0, 1, 2, 3, 4, 5, 6]);
      // 已存在的分类 id 保持不变，缺失项才重新插入。
      expect(byName(second, '提现').id, byName(first, '提现').id);
      expect(byName(second, '存款').id, byName(first, '存款').id);
      expect(removed, isNot(contains(byName(second, '套现').id)));
      expect(removed, isNot(contains(byName(second, '信用卡还款').id)));
      // 再调用一次不再新增。
      expect(await repo.getTransferCategories(l10n: l), hasLength(8));
      expect(
          (await db.select(db.categories).get())
              .where((c) => c.kind == 'transfer'),
          hasLength(8));
    });

    test('migrate 只补 category_id 为 NULL 的转账，不重置具名分类或其它分类', () async {
      final l = AppLocalizationsZh();
      await SeedService.createTransferCategory(db, l);
      final categories = await repo.getTransferCategories(l10n: l);
      final legacy = categories.firstWhere((c) => c.sortOrder < 0);
      final deposit = byName(categories, '存款');
      final expense = await repo.createCategory(name: 'QA 支出', kind: 'expense');
      final happenedAt = DateTime(2026, 10, 25, 9);

      final nullId = await repo.addTransaction(
          ledgerId: 1,
          type: 'transfer',
          amount: 5,
          accountId: cnyFrom,
          toAccountId: cnyTo,
          happenedAt: happenedAt);
      final depositId = await repo.addTransaction(
          ledgerId: 1,
          type: 'transfer',
          amount: 6,
          categoryId: deposit.id,
          accountId: cnyFrom,
          toAccountId: cnyTo,
          happenedAt: happenedAt);
      // 历史上被写成其它分类的转账也不应被重置。
      final dirtyTransferId = await repo.addTransaction(
          ledgerId: 1,
          type: 'transfer',
          amount: 7,
          categoryId: expense,
          accountId: cnyFrom,
          toAccountId: cnyTo,
          happenedAt: happenedAt);
      final expenseId = await repo.addTransaction(
          ledgerId: 1,
          type: 'expense',
          amount: 8,
          categoryId: expense,
          accountId: cnyFrom,
          happenedAt: happenedAt);

      await SeedService.migrateTransferTransactions(db);
      // 幂等：重复迁移结果不变。
      await SeedService.migrateTransferTransactions(db);

      expect((await repo.getTransactionById(nullId))!.categoryId, legacy.id);
      expect((await repo.getTransactionById(depositId))!.categoryId, deposit.id);
      expect(
          (await repo.getTransactionById(dirtyTransferId))!.categoryId, expense);
      expect((await repo.getTransactionById(expenseId))!.categoryId, expense);
      expect(
          (await db.select(db.categories).get())
              .where((c) => c.kind == 'transfer'),
          hasLength(8));
    });

    test('getTransferCategory 只合并 sortOrder<0 的 legacy 重复项，具名分类及其交易不动', () async {
      final l = AppLocalizationsZh();
      final categories = await repo.getTransferCategories(l10n: l);
      final legacy = categories.firstWhere((c) => c.sortOrder < 0);
      final withdraw = byName(categories, '提现');
      final deposit = byName(categories, '存款');
      final happenedAt = DateTime(2026, 10, 25, 9);

      // 造一条 legacy 脏数据（sortOrder<0）。
      final dupeLegacyId = await db.into(db.categories).insert(
            CategoriesCompanion.insert(
              name: '转账',
              kind: 'transfer',
              icon: const d.Value('swap_horiz'),
              sortOrder: const d.Value(-1),
              level: const d.Value(1),
              syncId: const d.Value('legacy-dupe-sync-id'),
            ),
          );
      final dupeTx = await repo.addTransaction(
          ledgerId: 1,
          type: 'transfer',
          amount: 1,
          categoryId: dupeLegacyId,
          accountId: cnyFrom,
          toAccountId: cnyTo,
          happenedAt: happenedAt);
      final withdrawTx = await repo.addTransaction(
          ledgerId: 1,
          type: 'transfer',
          amount: 2,
          categoryId: withdraw.id,
          accountId: cnyFrom,
          toAccountId: cnyTo,
          happenedAt: happenedAt);
      final depositTx = await repo.addTransaction(
          ledgerId: 1,
          type: 'transfer',
          amount: 3,
          categoryId: deposit.id,
          accountId: cnyFrom,
          toAccountId: cnyTo,
          happenedAt: happenedAt);

      final keeper = await repo.getTransferCategory();
      expect(keeper.id, legacy.id);
      expect(keeper.sortOrder, -1);

      final remaining = await (db.select(db.categories)
            ..where((c) => c.kind.equals('transfer')))
          .get();
      expect(remaining, hasLength(8));
      expect(remaining.any((c) => c.id == dupeLegacyId), isFalse);
      expect(remaining.map((c) => c.id), containsAll([withdraw.id, deposit.id]));
      expect(remaining.where((c) => c.sortOrder < 0).single.id, legacy.id);

      expect((await repo.getTransactionById(dupeTx))!.categoryId, keeper.id);
      expect((await repo.getTransactionById(withdrawTx))!.categoryId, withdraw.id);
      expect((await repo.getTransactionById(depositTx))!.categoryId, deposit.id);
      // 具名分类数量与名称保持不变。
      expect(
          remaining.where((c) => c.sortOrder >= 0).map((c) => c.name).toList()
            ..sort(),
          ['信用卡还款', '取款', '套现', '存款', '提现', '理财买入', '理财赎回']
            ..sort());
    });
  });

  group('转账分类记账页', () {
    transferCategoryTest('新转账分类区按顺序展示 8 类并默认选中「转账」', (tester) async {
      await openEditor(tester);
      final categories = await seedTransferCategories();

      expect(find.byKey(const ValueKey('transfer-category-section')),
          findsOneWidget);
      expect(find.byType(RecordingCategoryTile), findsNWidgets(8));
      expect(categories.map((c) => c.name).toList(), transferCategoryNames);
      for (var i = 0; i < categories.length; i++) {
        final category = categories[i];
        final target = categoryTile(category.id);
        expect(target, findsOneWidget, reason: category.name);
        expect(
            find.descendant(of: target, matching: find.text(category.name)),
            findsOneWidget,
            reason: category.name);
        final tileWidget = tester.widget<RecordingCategoryTile>(target);
        expect(tileWidget.selected, i == 0, reason: category.name);
        expect(tileWidget.label, transferCategoryNames[i]);
      }
      // 8 个中文名在 398x844 标准屏的顶卡内全部可见、可点（无需滚动）。
      final content =
          tester.getRect(find.byKey(const ValueKey('recording-content')));
      for (final category in categories) {
        final rect = tester.getRect(categoryTile(category.id));
        expect(rect.top, greaterThanOrEqualTo(content.top - .1));
        expect(rect.bottom, lessThanOrEqualTo(content.bottom + .1),
            reason: '${category.name} 应完整显示在顶卡内');
      }
      final pair = tester.getRect(find.byType(BeeTransferAccountPair));
      expect(pair.bottom, lessThanOrEqualTo(content.bottom + .1));

      // 图标使用各分类保存的图标，而非统一固定图标。
      final legacyIcon = tester.widget<RecordingCategoryIcon>(find.descendant(
          of: categoryTile(categories.first.id),
          matching: find.byType(RecordingCategoryIcon)));
      expect(legacyIcon.category.icon, 'swap_horiz');
      final depositIcon = tester.widget<RecordingCategoryIcon>(find.descendant(
          of: categoryTile(byName(categories, '存款').id),
          matching: find.byType(RecordingCategoryIcon)));
      expect(depositIcon.category.icon, 'account_balance');

      // 点选后只切换选中态。
      final withdraw = byName(categories, '提现');
      await pickCategory(tester, withdraw.id);
      expect(tile(tester, withdraw.id).selected, isTrue);
      expect(tile(tester, categories.first.id).selected, isFalse);
      expect(await db.select(db.transactions).get(), isEmpty);
      expect(tester.takeException(), isNull);
    });

    transferCategoryTest('选「提现」保存写入分类，编辑回显「提现」并改为「存款」后更新', (tester) async {
      await openEditor(tester);
      final categories = await seedTransferCategories();
      final legacy = categories.firstWhere((c) => c.sortOrder < 0);
      final withdraw = byName(categories, '提现');
      final deposit = byName(categories, '存款');

      await pickCategory(tester, withdraw.id);
      expect(tile(tester, withdraw.id).selected, isTrue);
      expect(tile(tester, legacy.id).selected, isFalse);
      await select(tester, true, 'QA 人民币现金');
      await select(tester, false, 'QA 人民币银行');
      await typeTen(tester);
      await tester.tap(find.byKey(const ValueKey('recording-save')));
      await tester.pumpAndSettle();

      final saved = (await db.select(db.transactions).get()).single;
      expect(saved.type, 'transfer');
      expect(saved.categoryId, withdraw.id);
      expect((await repo.getCategoryById(saved.categoryId!))!.name, '提现');
      expect(saved.accountId, cnyFrom);
      expect(saved.toAccountId, cnyTo);
      expect(saved.amount, 10);
      expect(find.text('打开主记账'), findsOneWidget);

      // 从真实编辑入口回显：初始分类为「提现」。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await openEditor(tester,
          page: TransactionEditorPage(
            initialKind: 'transfer',
            editingTransactionId: saved.id,
            initialCategoryId: saved.categoryId,
            initialAccountId: saved.accountId,
            initialToAccountId: saved.toAccountId,
            initialAmount: saved.amount,
            initialDate: saved.happenedAt,
            initialNote: saved.note,
            initialCurrencyCode: saved.currencyCode,
            initialNativeAmount: saved.nativeAmount,
          ));
      expect(tile(tester, withdraw.id).selected, isTrue);
      expect(tile(tester, deposit.id).selected, isFalse);
      expect(tile(tester, legacy.id).selected, isFalse);

      // 未做任何修改直接返回不应弹放弃确认（编辑非 legacy 分类不算脏草稿）。
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('打开主记账'), findsOneWidget);
      expect(await db.select(db.transactions).get(), hasLength(1));

      // 再次进入，改为「存款」并保存。
      await openEditor(tester,
          page: TransactionEditorPage(
            initialKind: 'transfer',
            editingTransactionId: saved.id,
            initialCategoryId: saved.categoryId,
            initialAccountId: saved.accountId,
            initialToAccountId: saved.toAccountId,
            initialAmount: saved.amount,
            initialDate: saved.happenedAt,
            initialNote: saved.note,
            initialCurrencyCode: saved.currencyCode,
            initialNativeAmount: saved.nativeAmount,
          ));
      await pickCategory(tester, deposit.id);
      expect(tile(tester, deposit.id).selected, isTrue);
      expect(tile(tester, withdraw.id).selected, isFalse);
      await tester.tap(find.byKey(const ValueKey('recording-save')));
      await tester.pumpAndSettle();

      final rows = await db.select(db.transactions).get();
      expect(rows, hasLength(1));
      final updated = rows.single;
      expect(updated.id, saved.id);
      expect(updated.categoryId, deposit.id);
      expect((await repo.getCategoryById(updated.categoryId!))!.name, '存款');
      expect(updated.amount, 10);
      expect(updated.accountId, cnyFrom);
      expect(updated.toAccountId, cnyTo);
      expect(tester.takeException(), isNull);
    });

    transferCategoryTest('复制转账回显原分类并新建同分类交易，原交易不变', (tester) async {
      final categories = await seedTransferCategories();
      final withdraw = byName(categories, '提现');
      final id = await repo.addTransaction(
          ledgerId: 1,
          type: 'transfer',
          amount: 12,
          categoryId: withdraw.id,
          accountId: cnyFrom,
          toAccountId: cnyTo,
          happenedAt: DateTime(2026, 10, 25, 9),
          note: 'QA 原转账',
          currencyCode: 'CNY',
          nativeAmount: 12);
      final source = (await repo.getTransactionById(id))!;

      await openEditor(tester,
          page: TransactionEditorPage.copy(
              source: source,
              tagIds: const <int>[],
              now: DateTime(2026, 10, 26, 10)));
      expect(tile(tester, withdraw.id).selected, isTrue);
      expect(find.text('QA 原转账'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('recording-save')));
      await tester.pumpAndSettle();

      final rows = await db.select(db.transactions).get();
      expect(rows, hasLength(2));
      final copied = rows.singleWhere((row) => row.id != id);
      expect(copied.categoryId, withdraw.id);
      expect(copied.type, 'transfer');
      expect(copied.amount, 12);
      expect(copied.accountId, cnyFrom);
      expect(copied.toAccountId, cnyTo);
      final original = (await repo.getTransactionById(id))!;
      expect(original.categoryId, withdraw.id);
      expect(original.amount, 12);
      expect(original.note, 'QA 原转账');
      expect(tester.takeException(), isNull);
    });

    transferCategoryTest('编辑带入非转账分类时回退默认「转账」，保存不写入非法分类', (tester) async {
      await openEditor(tester);
      final categories = await seedTransferCategories();
      final legacy = categories.firstWhere((c) => c.sortOrder < 0);
      final expenseId =
          await repo.createCategory(name: 'QA 非转账分类', kind: 'expense');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await openEditor(tester,
          page: TransactionEditorPage(
              initialKind: 'transfer', initialCategoryId: expenseId));
      expect(tile(tester, legacy.id).selected, isTrue);
      expect(find.byType(RecordingCategoryTile), findsNWidgets(8));

      await select(tester, true, 'QA 人民币现金');
      await select(tester, false, 'QA 人民币银行');
      await typeTen(tester);
      await tester.tap(find.byKey(const ValueKey('recording-save')));
      await tester.pumpAndSettle();

      final saved = (await db.select(db.transactions).get()).single;
      expect(saved.categoryId, legacy.id);
      expect(saved.categoryId, isNot(expenseId));
      expect((await repo.getCategoryById(saved.categoryId!))!.name, '转账');
      expect((await repo.getCategoryById(expenseId))!.name, 'QA 非转账分类');
      expect(tester.takeException(), isNull);
    });

    transferCategoryTest('「再记」后分类恢复默认「转账」，下一笔可再选新分类保存', (tester) async {
      await openEditor(tester);
      final categories = await seedTransferCategories();
      final legacy = categories.firstWhere((c) => c.sortOrder < 0);
      final withdraw = byName(categories, '提现');
      final deposit = byName(categories, '存款');

      await pickCategory(tester, withdraw.id);
      await select(tester, true, 'QA 人民币现金');
      await select(tester, false, 'QA 人民币银行');
      await typeTen(tester);
      await tester.tap(find.byKey(const ValueKey('recording-save-next')));
      await tester.pumpAndSettle();

      expect(find.byType(TransactionEditorPage), findsOneWidget);
      expect(find.byType(AmountEditorSheet), findsOneWidget);
      expect(tile(tester, legacy.id).selected, isTrue);
      expect(tile(tester, withdraw.id).selected, isFalse);
      final first = (await db.select(db.transactions).get()).single;
      expect(first.categoryId, withdraw.id);

      await pickCategory(tester, deposit.id);
      await select(tester, true, 'QA 人民币现金');
      await select(tester, false, 'QA 人民币银行');
      await typeTen(tester);
      await tester.tap(find.byKey(const ValueKey('recording-save')));
      await tester.pumpAndSettle();

      final rows = await db.select(db.transactions).get();
      expect(rows, hasLength(2));
      expect(rows.map((row) => row.categoryId).toList(),
          [withdraw.id, deposit.id]);
      expect(find.text('打开主记账'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('转账分类回显', () {
    transferCategoryTest('详情页标题、分类项与图标回显所选转账分类', (tester) async {
      final l = AppLocalizationsZh();
      final categories = await seedTransferCategories();
      final withdraw = byName(categories, '提现');
      final id = await repo.addTransaction(
          ledgerId: 1,
          type: 'transfer',
          amount: 12,
          categoryId: withdraw.id,
          accountId: cnyFrom,
          toAccountId: cnyTo,
          happenedAt: DateTime(2026, 10, 25, 9),
          currencyCode: 'CNY',
          nativeAmount: 12);

      await openDetail(tester, id);
      final detail = tester.widget<BeeTransactionDetail>(
          find.byType(BeeTransactionDetail));
      expect(detail.kind, BeeTransactionKind.transfer);
      expect(detail.title, '提现');
      final categoryItem =
          detail.items.singleWhere((item) => item.label == l.transferCategoryLabel);
      expect((categoryItem.value as Text).data, '提现');
      expect(find.text(l.transferCategoryLabel), findsOneWidget);
      expect(find.text('提现'), findsWidgets);

      final icon = tester.widget<RecordingCategoryIcon>(find.descendant(
          of: find.byType(BeeTransactionDetail),
          matching: find.byType(RecordingCategoryIcon)));
      expect(icon.category.id, withdraw.id);
      expect(icon.category.icon, 'account_balance_wallet');
      expect(
          tester
              .widgetList<BeeLineIcon>(find.descendant(
                  of: find.byType(BeeTransactionDetail),
                  matching: find.byType(BeeLineIcon)))
              .map((line) => line.name),
          contains('Wallet'));
      expect(tester.takeException(), isNull);
    });

    transferCategoryTest('legacy 转账详情仍显示「转账」，并带分类项与对应图标', (tester) async {
      final l = AppLocalizationsZh();
      final categories = await seedTransferCategories();
      final legacy = categories.firstWhere((c) => c.sortOrder < 0);
      final id = await repo.addTransaction(
          ledgerId: 1,
          type: 'transfer',
          amount: 12,
          categoryId: legacy.id,
          accountId: cnyFrom,
          toAccountId: cnyTo,
          happenedAt: DateTime(2026, 10, 25, 9),
          currencyCode: 'CNY',
          nativeAmount: 12);

      await openDetail(tester, id);
      final detail = tester.widget<BeeTransactionDetail>(
          find.byType(BeeTransactionDetail));
      expect(detail.title, '转账');
      final categoryItem =
          detail.items.singleWhere((item) => item.label == l.transferCategoryLabel);
      expect((categoryItem.value as Text).data, '转账');
      final icon = tester.widget<RecordingCategoryIcon>(find.descendant(
          of: find.byType(BeeTransactionDetail),
          matching: find.byType(RecordingCategoryIcon)));
      expect(icon.category.id, legacy.id);
      expect(
          tester
              .widgetList<BeeLineIcon>(find.descendant(
                  of: find.byType(BeeTransactionDetail),
                  matching: find.byType(BeeLineIcon)))
              .map((line) => line.name),
          contains('ArrowLeftRight'));
      expect(tester.takeException(), isNull);
    });
  });

  transferCategoryTest('persistTransferDraft 合法分类写入、非法分类回退 legacy、编辑可改分类', (tester) async {
    late WidgetRef ref;
    await tester.pumpWidget(ProviderScope(
        overrides: overrides(),
        child: Consumer(builder: (context, value, _) {
          ref = value;
          return const SizedBox();
        })));
    await tester.pump();

    final categories = await seedTransferCategories();
    final legacy = categories.firstWhere((c) => c.sortOrder < 0);
    final deposit = byName(categories, '存款');
    final withdraw = byName(categories, '提现');
    final expenseId =
        await repo.createCategory(name: 'QA 支出分类', kind: 'expense');

    AmountEditorResult draft() => (
          amount: 10,
          continueAdding: false,
          note: null,
          date: DateTime(2026, 10, 25),
          accountId: null,
          tagIds: const <int>[],
          pendingAttachments: const <File>[],
          excludeFromStats: false,
          excludeFromBudget: false,
          currencyCode: 'CNY',
          nativeAmount: 10,
          reimbursementStatus: 0,
          reimbursedAmount: 0,
          reimbursementAccountId: null,
          reimbursementDate: null,
          paymentChannel: null,
          discountAmount: 0,
        );

    // 非法分类（非 kind=transfer）回退 legacy。
    await persistTransferDraft(ref,
        ledgerId: 1,
        fromAccountId: cnyFrom,
        toAccountId: cnyTo,
        result: draft(),
        editingId: null,
        onCreated: (_) {},
        categoryId: expenseId);
    var rows = await db.select(db.transactions).get();
    expect(rows, hasLength(1));
    expect(rows.single.categoryId, legacy.id);

    // 不存在的分类 id 也回退 legacy。
    await persistTransferDraft(ref,
        ledgerId: 1,
        fromAccountId: cnyFrom,
        toAccountId: cnyTo,
        result: draft(),
        editingId: null,
        onCreated: (_) {},
        categoryId: 987654);
    rows = await db.select(db.transactions).get();
    expect(rows, hasLength(2));
    expect(rows.last.categoryId, legacy.id);

    // 合法分类写入所选。
    await persistTransferDraft(ref,
        ledgerId: 1,
        fromAccountId: cnyFrom,
        toAccountId: cnyTo,
        result: draft(),
        editingId: null,
        onCreated: (_) {},
        categoryId: deposit.id);
    rows = await db.select(db.transactions).get();
    expect(rows, hasLength(3));
    final created = rows.last;
    expect(created.categoryId, deposit.id);
    expect((await repo.getCategoryById(created.categoryId!))!.name, '存款');

    // 编辑：换成另一个合法转账分类。
    await persistTransferDraft(ref,
        ledgerId: 1,
        fromAccountId: cnyFrom,
        toAccountId: cnyTo,
        result: draft(),
        editingId: created.id,
        onCreated: (_) => fail('编辑不应新建交易'),
        categoryId: withdraw.id);
    rows = await db.select(db.transactions).get();
    expect(rows, hasLength(3));
    expect(rows.last.id, created.id);
    expect(rows.last.categoryId, withdraw.id);

    // 编辑：不传 categoryId 保持旧行为，写回 legacy。
    await persistTransferDraft(ref,
        ledgerId: 1,
        fromAccountId: cnyFrom,
        toAccountId: cnyTo,
        result: draft(),
        editingId: created.id,
        onCreated: (_) => fail('编辑不应新建交易'));
    rows = await db.select(db.transactions).get();
    expect(rows, hasLength(3));
    expect(rows.last.categoryId, legacy.id);
    expect(tester.takeException(), isNull);
  });
}
