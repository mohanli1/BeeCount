import 'dart:async';

import 'package:beecount/cloud/sync_service.dart';
import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/pages/budget/budget_detail_page.dart';
import 'package:beecount/pages/budget/budget_edit_page.dart';
import 'package:beecount/pages/budget/budget_list_helpers.dart';
import 'package:beecount/pages/budget/budget_page.dart';
import 'package:beecount/pages/budget/budget_transactions_page.dart';
import 'package:beecount/pages/budget/budget_transfer_page.dart';
import 'package:beecount/pages/budget/widgets/budget_list_card.dart';
import 'package:beecount/providers.dart';
import 'package:beecount/providers/budget_providers.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Repo extends LocalRepository {
  _Repo(super.db);
  bool fail = false;
  Completer<void>? gate;
  @override
  Future<List<Budget>> getActiveBudgetsForMonth(
      int ledgerId, DateTime month) async {
    await gate?.future;
    if (fail) throw StateError('synthetic budget list failure');
    return super.getActiveBudgetsForMonth(ledgerId, month);
  }
}

void main() {
  late BeeDatabase db;
  late _Repo repo;
  late ProviderContainer c;
  late int parent, child, total, category;
  late DateTime at;

  setUp(() async {
    SharedPreferences.setMockInitialValues(
        {'auto_sync': false, 'home_budget_card_enabled': true});
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    repo = _Repo(db);
    await db.customStatement(
        "INSERT INTO ledgers(id,name,currency,month_start_day) VALUES(1,'预算测试','USD',8)");
    parent = await repo.createCategory(
        name: '合成餐饮', kind: 'expense', icon: 'restaurant');
    child = await repo.createSubCategory(
        name: '合成午餐', kind: 'expense', parentId: parent);
    total = await repo.createBudget(
        ledgerId: 1, type: 'total', amount: 200, startDay: 1);
    category = await repo.createBudget(
        ledgerId: 1, type: 'category', categoryId: parent, amount: 100);
    at = budgetAnchorDate(DateTime.now()).add(const Duration(hours: 12));
    final now = at.millisecondsSinceEpoch ~/ 1000;
    await db.customStatement(
        "INSERT INTO transactions(ledger_id,type,amount,native_amount,category_id,happened_at,exclude_from_stats,exclude_from_budget) VALUES(1,'expense',100,NULL,$parent,$now,0,0),(1,'expense',30,NULL,$child,$now,1,0),(1,'expense',12,85.2,$child,$now,0,0),(1,'expense',500,NULL,$parent,$now,0,1),(1,'income',99,NULL,NULL,$now,0,0)");
    c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      repositoryProvider.overrideWithValue(repo),
      currentLedgerIdProvider.overrideWith((ref) => 1),
      syncServiceProvider.overrideWithValue(LocalOnlySyncService())
    ]);
  });

  tearDown(() async {
    c.dispose();
    await db.close();
  });

  Future<void> ready(WidgetTester t, Finder f) async {
    for (var i = 0; i < 100; i++) {
      await t.pump(const Duration(milliseconds: 30));
      if (f.evaluate().isNotEmpty) {
        await t.pump(const Duration(milliseconds: 300));
        return;
      }
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(f, findsWidgets);
  }

  Future<void> open(WidgetTester t,
      {bool narrow = false, Finder? target}) async {
    t.view.physicalSize = narrow ? const Size(320, 568) : const Size(398, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await c.read(currentLedgerProvider.future);
    await t.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
            theme: beeTheme(
                brightness: narrow ? Brightness.dark : Brightness.light),
            locale: narrow ? const Locale('en') : const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(narrow ? 1.4 : 1)),
                child: child!),
            home: const BudgetPage())));
    await ready(t, target ?? find.byType(CustomScrollView));
  }

  AppLocalizations l(WidgetTester t) =>
      AppLocalizations.of(t.element(find.byType(BudgetPage)));

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump(const Duration(seconds: 3));
  }

  /// 预算页/编辑页用的是自定义 BeePageHeader(BackButton)，不是 AppBar，
  /// 所以 pageBack() 找不到 Cupertino 返回按钮；统一点 Material BackButton。
  Future<void> back(WidgetTester t) async {
    await t.tap(find.byType(BackButton).last);
    await t.pumpAndSettle();
  }

  Future<List<Map<String, Object?>>> tx() async =>
      (await db.customSelect('SELECT * FROM transactions ORDER BY id').get())
          .map((r) => r.data)
          .toList();

  testWidgets('预算列表：名称/期间/期数/进度/剩余，含子类与报销口径、超支负数', (t) async {
    final before = await tx();
    await open(t);
    final l10n = l(t);
    final month = budgetMonthLabel(DateTime.now());
    final totalCard = find.byKey(ValueKey('budget-card-$total'));
    final categoryCard = find.byKey(ValueKey('budget-card-$category'));
    expect(totalCard, findsOneWidget);
    expect(categoryCard, findsOneWidget);
    expect(find.text('${l10n.budgetTypeTotalLabel} - $month'), findsOneWidget);
    expect(find.text('合成餐饮 - $month'), findsOneWidget);
    expect(find.text('1/1'), findsNWidgets(2));
    // 总预算：100 + 30 + 85.2 = 215.2 / 200 = 108%，剩余 -15.2。
    expect(find.text('108% of \$200'), findsOneWidget);
    expect(find.textContaining('-\$15.2'), findsWidgets);
    // 分类预算：只算 合成餐饮 及其子类，215.2 / 100 = 215%。
    expect(find.text('215% of \$100'), findsOneWidget);
    expect(find.byType(BudgetListCard), findsNWidgets(2));
    expect(await tx(), before);
    await close(t);
  });

  testWidgets('筛选下拉切换预算类型/统计维度，期间左右切换刷新卡片期间', (t) async {
    await open(t);
    final l10n = l(t);
    await t.tap(find.byKey(const ValueKey('budget-filter-type')));
    await t.pumpAndSettle();
    for (final key in [
      'budget-filter-option-all',
      'budget-filter-option-expense',
      'budget-filter-option-income',
      'budget-filter-option-total',
      'budget-filter-option-category',
    ]) {
      expect(find.byKey(ValueKey(key)), findsOneWidget);
    }
    await t.tap(find.byKey(const ValueKey('budget-filter-option-category')));
    await t.pumpAndSettle();
    expect(find.byKey(ValueKey('budget-card-$category')), findsOneWidget);
    expect(find.byKey(ValueKey('budget-card-$total')), findsNothing);

    await t.tap(find.byKey(const ValueKey('budget-filter-type')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('budget-filter-option-income')));
    await t.pumpAndSettle();
    expect(find.byType(BudgetListCard), findsNothing);
    expect(find.text(l10n.budgetEmptyFiltered), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('budget-filter-type')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('budget-filter-option-all')));
    await t.pumpAndSettle();
    expect(find.byType(BudgetListCard), findsNWidgets(2));

    final now = DateTime.now();
    final next = DateTime(now.year, now.month + 1);
    await t.tap(find.byKey(const ValueKey('budget-period-next')));
    await t.pumpAndSettle();
    expect(find.textContaining('- ${budgetMonthLabel(next)}'), findsNWidgets(2));
    // 长期预算下个月也生效，执行进度从 0 开始。
    expect(find.text('0% of \$200'), findsOneWidget);
    expect(find.text('0% of \$100'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('budget-period-prev')));
    await t.pumpAndSettle();
    expect(find.textContaining('- ${budgetMonthLabel(DateTime.now())}'),
        findsNWidgets(2));
    await close(t);
  });

  testWidgets('点预算卡弹出操作菜单：详情/查看交易/预算转移/编辑/删除', (t) async {
    await open(t);
    final l10n = l(t);
    await t.tap(find.byKey(ValueKey('budget-card-$category')));
    await t.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('合成餐饮'), findsOneWidget);
    for (final key in [
      'budget-action-detail',
      'budget-action-transactions',
      'budget-action-transfer',
      'budget-action-edit',
      'budget-action-delete',
    ]) {
      expect(find.byKey(ValueKey(key)), findsOneWidget);
    }
    // 取消（关闭弹层）不产生任何改动。
    await t.tapAt(const Offset(200, 80));
    await t.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(await repo.getAllBudgets(1), hasLength(2));

    await t.tap(find.byKey(ValueKey('budget-card-$category')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('budget-action-edit')));
    await t.pumpAndSettle();
    expect(find.byType(BudgetEditPage), findsOneWidget);
    expect(t.widget<BudgetEditPage>(find.byType(BudgetEditPage)).budget!.id,
        category);
    await back(t);

    await t.tap(find.byKey(ValueKey('budget-card-$category')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('budget-action-delete')));
    await t.pumpAndSettle();
    expect(find.text(l10n.budgetDeleteConfirm), findsOneWidget);
    await t.tap(find.widgetWithText(BeeButton, l10n.commonDelete).last);
    await t.pumpAndSettle();
    // 删分类预算保留总预算（删总预算才会级联同期间分类预算，属既有语义）。
    expect(await repo.getAllBudgets(1), hasLength(1));
    expect(find.byKey(ValueKey('budget-card-$category')), findsNothing);
    expect(find.byKey(ValueKey('budget-card-$total')), findsOneWidget);
    expect(t.takeException(), isNull);
    await close(t);
  });

  testWidgets('预算详情显示初始金额、转入拆出与本期有效预算', (t) async {
    await repo.createBudgetTransfer(
        ledgerId: 1,
        toBudgetId: category,
        amount: 20,
        periodKey: budgetMonthKey(DateTime.now()));
    await open(t);
    await t.tap(find.byKey(ValueKey('budget-card-$category')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('budget-action-detail')));
    await t.pumpAndSettle();
    expect(find.byType(BudgetDetailPage), findsOneWidget);
    // 初始 100 + 转入 20 = 有效 120；进度文案随有效预算变化。
    expect(find.text('179% of \$120'), findsOneWidget);
    expect(find.textContaining('+\$20'), findsWidgets);
    expect(find.byKey(const ValueKey('budget-detail-transactions')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('budget-detail-transfer')),
        findsOneWidget);
    await back(t);
    await close(t);
  });

  testWidgets('查看交易与预算口径一致：子类计入、预算排除项剔除、报销折算', (t) async {
    await open(t);
    await t.tap(find.byKey(ValueKey('budget-card-$total')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('budget-action-transactions')));
    await t.pumpAndSettle();
    expect(find.byType(BudgetTransactionsPage), findsOneWidget);
    expect(find.byType(BeeMenuRow), findsNWidgets(3));
    expect(find.text('合成午餐'), findsNWidgets(2));
    expect(find.text('\$100.00'), findsOneWidget);
    expect(find.text('\$30.00'), findsOneWidget);
    expect(find.text('\$85.20'), findsOneWidget);
    expect(find.text('\$500.00'), findsNothing);
    await back(t);
    await close(t);
  });

  testWidgets('重复预算：期数徽标切换期间，详情页列出各期执行情况', (t) async {
    final now = DateTime.now();
    final prev = DateTime(now.year, now.month - 1);
    final r1 = await repo.createBudgetAdvanced(
        ledgerId: 1,
        type: 'total',
        amount: 88,
        name: '重复预算',
        startMonth: budgetMonthKey(prev),
        endMonth: budgetMonthKey(prev),
        statType: 'expense');
    final r2 = await repo.createBudgetAdvanced(
        ledgerId: 1,
        type: 'total',
        amount: 88,
        name: '重复预算',
        startMonth: budgetMonthKey(now),
        endMonth: budgetMonthKey(now),
        statType: 'expense');
    await open(t);
    final l10n = l(t);
    final card2 = find.byKey(ValueKey('budget-card-$r2'));
    await t.ensureVisible(card2);
    await t.pumpAndSettle();
    expect(find.descendant(of: card2, matching: find.text('2/2')),
        findsOneWidget);
    await t.tap(find.byKey(ValueKey('budget-period-badge-$r2')));
    await t.pumpAndSettle();
    expect(find.byKey(ValueKey('budget-period-option-$r1')), findsOneWidget);
    expect(find.byKey(ValueKey('budget-period-option-$r2')), findsOneWidget);
    await t.tap(find.byKey(ValueKey('budget-period-option-$r1')));
    await t.pumpAndSettle();
    // 切到上一期：只显示上一期生效的重复预算，期数 1/2。
    expect(find.text('重复预算 - ${budgetMonthLabel(prev)}'), findsOneWidget);
    expect(find.byKey(ValueKey('budget-card-$r1')), findsOneWidget);
    expect(find.byKey(ValueKey('budget-card-$r2')), findsNothing);

    await t.tap(find.byKey(ValueKey('budget-card-$r1')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('budget-action-detail')));
    await t.pumpAndSettle();
    expect(find.text(l10n.budgetDetailPeriods), findsOneWidget);
    expect(find.byKey(ValueKey('budget-period-row-$r1')), findsOneWidget);
    expect(find.byKey(ValueKey('budget-period-row-$r2')), findsOneWidget);
    await t.tap(find.byKey(ValueKey('budget-period-row-$r2')));
    await t.pumpAndSettle();
    // 跳到下一期详情：期数 2/2、期间为当前月。
    expect(find.text('重复预算 - ${budgetMonthLabel(now)}'), findsOneWidget);
    expect(find.text('2/2'), findsOneWidget);
    expect(t.takeException(), isNull);
    await close(t);
  });

  testWidgets('预算转移全过程：无预算转入→有效预算增加→记录/条数→详情→删除还原', (t) async {
    await open(t);
    final l10n = l(t);
    expect(find.text('0${l10n.budgetTransferEntryUnit} ›'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('budget-transfer-entry')));
    await t.pumpAndSettle();
    expect(find.byType(BudgetTransferListPage), findsOneWidget);
    expect(find.text(l10n.budgetTransferEmpty), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('budget-transfer-add')));
    await t.pumpAndSettle();
    expect(find.byType(BudgetTransferEditorPage), findsOneWidget);

    // 转出 = 无预算（默认），转入 = 合成餐饮。
    await t.tap(find.byKey(const ValueKey('budget-transfer-to')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(ValueKey('budget-transfer-option-$category-to')));
    await t.pumpAndSettle();
    await t.enterText(
        find.byKey(const ValueKey('budget-transfer-amount')), '20');
    await t.enterText(find.byKey(const ValueKey('budget-transfer-note')), '加餐');
    await t.tap(find.byKey(const ValueKey('budget-transfer-save')));
    await t.pumpAndSettle();
    expect(find.byType(BudgetTransferListPage), findsOneWidget);
    expect(find.textContaining('无预算 → 合成餐饮'), findsOneWidget);
    expect(find.textContaining('加餐'), findsOneWidget);
    expect(await repo.countBudgetTransfers(1), 1);

    await back(t);
    expect(find.text('1${l10n.budgetTransferEntryUnit} ›'), findsOneWidget);
    expect(find.text('179% of \$120'), findsOneWidget);

    // 详情：初始 100 + 转入 20 = 120，本期转移一条。
    await t.tap(find.byKey(ValueKey('budget-card-$category')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('budget-action-detail')));
    await t.pumpAndSettle();
    expect(find.text('179% of \$120'), findsOneWidget);
    expect(find.textContaining('无预算 → 合成餐饮'), findsOneWidget);
    await back(t);

    // 删除转移 → 有效预算恢复 100，条数归零。
    await t.tap(find.byKey(const ValueKey('budget-transfer-entry')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('budget-transfer-delete-1')));
    await t.pumpAndSettle();
    expect(find.text(l10n.budgetTransferDeleteConfirm), findsOneWidget);
    await t.tap(find.widgetWithText(BeeButton, l10n.commonDelete).last);
    await t.pumpAndSettle();
    expect(find.text(l10n.budgetTransferEmpty), findsOneWidget);
    expect(await repo.countBudgetTransfers(1), 0);
    await back(t);
    expect(find.text('0${l10n.budgetTransferEntryUnit} ›'), findsOneWidget);
    expect(find.text('215% of \$100'), findsOneWidget);
    expect(t.takeException(), isNull);
    await close(t);
  });

  testWidgets('预算转移校验：未选预算对/金额非法/转出超过可用金额均不写入', (t) async {
    await open(t);
    final l10n = l(t);
    await t.tap(find.byKey(const ValueKey('budget-transfer-entry')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('budget-transfer-add')));
    await t.pumpAndSettle();

    // 两侧都是「无预算」→ 非法。
    await t.enterText(
        find.byKey(const ValueKey('budget-transfer-amount')), '10');
    await t.tap(find.byKey(const ValueKey('budget-transfer-save')));
    await t.pumpAndSettle();
    expect(find.text(l10n.budgetTransferInvalidPair), findsOneWidget);
    expect(await repo.countBudgetTransfers(1), 0);

    // 转出 = 合成餐饮（本期有效预算 100，已用 215.2 → 可用额度按有效预算 100 校验）。
    await t.tap(find.byKey(const ValueKey('budget-transfer-from')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(ValueKey('budget-transfer-option-$category-from')));
    await t.pumpAndSettle();
    await t.enterText(
        find.byKey(const ValueKey('budget-transfer-amount')), '101');
    await t.tap(find.byKey(const ValueKey('budget-transfer-save')));
    await t.pumpAndSettle();
    expect(find.text(l10n.budgetTransferExceeds), findsOneWidget);
    expect(await repo.countBudgetTransfers(1), 0);

    // 金额为 0 → 非法。
    await t.enterText(
        find.byKey(const ValueKey('budget-transfer-amount')), '0');
    await t.tap(find.byKey(const ValueKey('budget-transfer-save')));
    await t.pumpAndSettle();
    expect(find.text(l10n.budgetTransferAmountHint), findsWidgets);
    expect(await repo.countBudgetTransfers(1), 0);
    await back(t);
    await close(t);
  });

  testWidgets('长按拖动排序：拖拽监听器包裹卡片，回调写入本地顺序并在重开页面后保留', (t) async {
    final cat2 = await repo.createBudget(
        ledgerId: 1, type: 'category', categoryId: child, amount: 50);
    await open(t);
    expect(find.byType(SliverReorderableList), findsOneWidget);
    // 长按拖拽由 ReorderableDelayedDragStartListener 提供（SliverReorderableList
    // 要求调用方自己包）；每张卡片都必须在监听器内，否则长按不会开始拖动。
    expect(find.byType(ReorderableDelayedDragStartListener), findsNWidgets(3));
    expect(
        find.descendant(
            of: find.byType(ReorderableDelayedDragStartListener),
            matching: find.byType(BudgetListCard)),
        findsNWidgets(3));
    final list = t.widget<SliverReorderableList>(
        find.byType(SliverReorderableList));
    // 把第一张卡拖到末尾（原始顺序 total, category, cat2）。
    list.onReorder(0, 3);
    await t.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('budget_order_1'),
        ['$category', '$cat2', '$total']);
    final firstY =
        t.getTopLeft(find.byKey(ValueKey('budget-card-$category'))).dy;
    final lastY = t.getTopLeft(find.byKey(ValueKey('budget-card-$total'))).dy;
    expect(firstY, lessThan(lastY));
    await close(t);
    // 重开页面顺序仍保留。
    await open(t);
    expect(
        t.getTopLeft(find.byKey(ValueKey('budget-card-$category'))).dy,
        lessThan(t
            .getTopLeft(find.byKey(ValueKey('budget-card-$total')))
            .dy));
    await close(t);
  });

  testWidgets('共享编辑者只读：无新增/编辑/转移/删除，仍可看详情与首页开关', (t) async {
    await db.customStatement(
        "UPDATE ledgers SET is_shared=1,my_role='editor' WHERE id=1");
    await open(t);
    final l10n = l(t);
    expect(find.byKey(const ValueKey('budget-add')), findsNothing);
    await t.tap(find.byKey(ValueKey('budget-card-$category')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('budget-action-detail')), findsOneWidget);
    expect(find.byKey(const ValueKey('budget-action-transactions')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('budget-action-transfer')), findsNothing);
    expect(find.byKey(const ValueKey('budget-action-edit')), findsNothing);
    expect(find.byKey(const ValueKey('budget-action-delete')), findsNothing);
    await t.tapAt(const Offset(200, 80));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text(l10n.budgetShowOnHome));
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.budgetShowOnHome));
    await t.pumpAndSettle();
    expect(
        (await SharedPreferences.getInstance())
            .getBool('home_budget_card_enabled'),
        false);
    expect(t.takeException(), isNull);
    await close(t);
  });

  testWidgets('空预算：显示原空态与新增总预算路由；共享编辑者不显示新增', (t) async {
    await repo.deleteBudget(total);
    await repo.deleteBudget(category);
    await open(t, target: find.byType(BeeEmptyState));
    final l10n = l(t);
    expect(find.text(l10n.budgetEmptyHint), findsOneWidget);
    await t.tap(find.text(l10n.budgetAddTotal));
    await t.pumpAndSettle();
    expect(find.byType(BudgetEditPage), findsOneWidget);
    expect(t.widget<BudgetEditPage>(find.byType(BudgetEditPage)).budget, isNull);
    await back(t);
    await close(t);
  });

  testWidgets('空预算共享编辑者：隐藏新增入口', (t) async {
    await db.customStatement(
        "UPDATE ledgers SET is_shared=1,my_role='editor' WHERE id=1");
    await repo.deleteBudget(total);
    await repo.deleteBudget(category);
    await open(t, target: find.byType(BeeEmptyState));
    final l10n = l(t);
    expect(find.text(l10n.budgetEmptyHint), findsOneWidget);
    expect(find.text(l10n.budgetAddTotal), findsNothing);
    expect(find.byKey(const ValueKey('budget-add')), findsNothing);
    await close(t);
  });

  testWidgets('列表读取失败可重试；加载中不误显示空态', (t) async {
    repo.gate = Completer<void>();
    await open(t, target: find.byType(CircularProgressIndicator));
    expect(find.byType(BeeEmptyState), findsNothing);
    repo.gate!.complete();
    await ready(t, find.byType(CustomScrollView));
    expect(find.byType(BudgetListCard), findsNWidgets(2));
    await close(t);

    repo.fail = true;
    final now = DateTime.now();
    c.invalidate(budgetListProvider(
        (ledgerId: 1, month: DateTime(now.year, now.month))));
    await open(t, target: find.byType(BeeEmptyState));
    expect(find.textContaining('synthetic budget list failure'), findsOneWidget);
    repo.fail = false;
    await t.tap(find.text(l(t).v4RecordingRetry));
    await ready(t, find.byType(CustomScrollView));
    expect(find.byType(BudgetListCard), findsNWidgets(2));
    await close(t);
  });

  testWidgets('320 英文深色 140% 大字：筛选、卡片、说明与首页开关可达', (t) async {
    await open(t, narrow: true);
    expect(find.byType(BudgetListCard), findsNWidgets(2));
    await t.ensureVisible(find.text(l(t).budgetShowOnHome));
    await t.pumpAndSettle();
    expect(find.byType(BeeToggleRow), findsOneWidget);
    expect(t.takeException(), isNull);
    await close(t);
  });

  test('预算排序纯函数：保存顺序优先，未记录的按原顺序追加', () {
    final items = [1, 2, 3, 4];
    expect(orderBySavedBudgetIds(items, [3, 1], (int x) => x), [3, 1, 2, 4]);
    expect(orderBySavedBudgetIds(items, const [], (int x) => x), items);
  });
}
