import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/budget_repository.dart';
import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/pages/budget/budget_track_settings_page.dart';
import 'package:beecount/pages/main/home/widgets/mint_home_cards.dart';
import 'package:beecount/providers.dart';
import 'package:beecount/providers/calendar_providers.dart';
import 'package:beecount/providers/budget_providers.dart';
import 'package:beecount/providers/daily_budget_provider.dart';
import 'package:beecount/providers/budget_track_provider.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _TxRow = ({
  Transaction t,
  Category? category,
  List<Tag> tags,
  List<TransactionAttachment> attachments,
  Account? account,
});

_TxRow _row(Transaction t, Category? c) => (
      t: t,
      category: c,
      tags: const <Tag>[],
      attachments: const <TransactionAttachment>[],
      account: null,
    );

Category _cat(int id, String name, {int? parentId, int level = 1}) => Category(
      id: id,
      name: name,
      kind: 'expense',
      sortOrder: id,
      parentId: parentId,
      level: level,
      iconType: 'material',
    );

Transaction _tx(int id, double amount, int categoryId, DateTime at) =>
    Transaction(
      id: id,
      ledgerId: 1,
      type: 'expense',
      amount: amount,
      categoryId: categoryId,
      happenedAt: at,
      excludeFromStats: false,
      excludeFromBudget: false,
    );

String _todayKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

Widget _app(ProviderContainer container, Widget home) {
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: beeTheme(),
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    ),
  );
}

ProviderContainer _container({
  required Map<String, Object> prefs,
  required double todayExpense,
  List<CategoryBudgetUsage> categoryBudgets = const [],
  List<Category> categories = const [],
  List<_TxRow> todayRows = const [],
  List<_TxRow> monthRows = const [],
}) {
  final now = DateTime.now();
  return ProviderContainer(overrides: [
    currentLedgerIdProvider.overrideWith((ref) => 1),
    hideAmountsProvider.overrideWith((ref) => false),
    currentLedgerCurrencyProvider.overrideWithValue('CNY'),
    categoriesProvider.overrideWith((ref) async => categories),
    dailyTotalsByMonthProvider.overrideWith(
        (ref, arg) async => {_todayKey(now): (0.0, todayExpense)}),
    budgetOverviewProvider.overrideWith((ref) async => BudgetOverview(
          totalBudget: BudgetUsage(used: 0, budget: 1000),
          categoryBudgets: categoryBudgets,
          daysRemaining: 10,
          dailyAvailable: 100,
        )),
    transactionsByDateProvider.overrideWith((ref, arg) async => todayRows),
    budgetTrackMonthTransactionsProvider
        .overrideWith((ref, arg) async => monthRows),
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('预算环按剩余预算变色', () {
    testWidgets('超支时环、进度弧与「剩余」文字都用 error 红', (tester) async {
      SharedPreferences.setMockInitialValues({'daily_budget_1': 46.0});
      final container = _container(prefs: {}, todayExpense: 47.07);
      addTearDown(container.dispose);
      await container.read(dailyBudgetProvider(1).future);
      await tester.pumpWidget(
          _app(container, const Scaffold(body: MintHomeCards())));
      await tester.pumpAndSettle();

      final theme = Theme.of(tester.element(find.byType(MintHomeCards)));
      final ring = tester.widget<CustomPaint>(
          find.byKey(const ValueKey('budget-ring-paint')));
      final painter = ring.painter as BudgetRingPainter;
      expect(painter.color, theme.colorScheme.error);
      expect(painter.rate, 1.0);

      final remaining = tester
          .widget<Text>(find.byKey(const ValueKey('budget-ring-remaining')));
      expect(remaining.data, '-¥1.07');
      expect(remaining.style?.color, theme.colorScheme.error);
    });

    testWidgets('未超支时环用主题色，剩余文字不标红', (tester) async {
      SharedPreferences.setMockInitialValues({'daily_budget_1': 46.0});
      final container = _container(prefs: {}, todayExpense: 20.0);
      addTearDown(container.dispose);
      await container.read(dailyBudgetProvider(1).future);
      await tester.pumpWidget(
          _app(container, const Scaffold(body: MintHomeCards())));
      await tester.pumpAndSettle();

      final theme = Theme.of(tester.element(find.byType(MintHomeCards)));
      final ring = tester.widget<CustomPaint>(
          find.byKey(const ValueKey('budget-ring-paint')));
      final painter = ring.painter as BudgetRingPainter;
      expect(painter.color, theme.colorScheme.primary);

      final remaining = tester
          .widget<Text>(find.byKey(const ValueKey('budget-ring-remaining')));
      expect(remaining.data, '¥26.00');
      expect(remaining.style?.color, isNot(theme.colorScheme.error));
    });
  });

  group('预算追踪多预算 + 自定义', () {
    testWidgets('默认同时显示独立日预算 + 多条分类月度预算，并可逐项移除/添加自定义',
        (tester) async {
      SharedPreferences.setMockInitialValues({'daily_budget_1': 100.0});
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final food = _cat(1, '餐饮');
      final lunch = _cat(2, '午餐', parentId: 1, level: 2);
      final traffic = _cat(3, '交通');
      final t1 = _tx(1, 20, 2, today.add(const Duration(hours: 12)));
      final t2 = _tx(2, 40, 2, today.add(const Duration(hours: 13)));
      final cats = [
        CategoryBudgetUsage(
          budgetId: 11,
          categoryId: 1,
          categoryName: '餐饮',
          usage: BudgetUsage(used: 100, budget: 300, name: '餐饮月度'),
          statType: 'expense',
        ),
        CategoryBudgetUsage(
          budgetId: 12,
          categoryId: 3,
          categoryName: '交通',
          usage: BudgetUsage(used: 250, budget: 200),
          statType: 'expense',
        ),
        CategoryBudgetUsage(
          budgetId: 13,
          categoryId: 9,
          categoryName: '工资',
          usage: BudgetUsage(used: 0, budget: 5000, statType: 'income'),
          statType: 'income',
        ),
      ];
      final container = _container(
        prefs: {},
        todayExpense: 20,
        categoryBudgets: cats,
        categories: [food, lunch, traffic],
        todayRows: [_row(t1, lunch)],
        monthRows: [_row(t1, lunch), _row(t2, lunch)],
      );
      addTearDown(container.dispose);
      await container.read(dailyBudgetProvider(1).future);
      await container.read(budgetTrackConfigProvider(1).future);
      await tester.pumpWidget(
          _app(container, const Scaffold(body: MintHomeCards())));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('budget-track-row-daily')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('budget-track-row-cat-11')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('budget-track-row-cat-12')),
          findsOneWidget);
      // 收入预算不进入预算追踪。
      expect(find.byKey(const ValueKey('budget-track-row-cat-13')),
          findsNothing);
      expect(find.textContaining('餐饮月度'), findsOneWidget);
      expect(find.textContaining('交通 月度预算'), findsOneWidget);
      expect(find.textContaining('超支'), findsOneWidget);

      final notifier = container.read(budgetTrackConfigProvider(1).notifier);

      // 移除分类预算：卡片上立即消失。
      await notifier.setCategoryBudgetTracked(11, false);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('budget-track-row-cat-11')),
          findsNothing);
      expect(find.byKey(const ValueKey('budget-track-row-cat-12')),
          findsOneWidget);

      // 关闭独立日预算。
      await notifier.setShowDaily(false);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('budget-track-row-daily')),
          findsNothing);

      // 自定义每日预算（关联一级分类「餐饮」，含子类「午餐」）：今日 20 / 30 = 67%。
      await notifier.addCustom(const CustomBudgetTrack(
        id: 'c-daily',
        name: '咖啡预算',
        amount: 30,
        period: 'daily',
        categoryId: 1,
        categoryName: '餐饮',
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('budget-track-row-custom-c-daily')),
          findsOneWidget);
      expect(find.textContaining('咖啡预算 每日预算'), findsOneWidget);
      expect(find.textContaining('¥20.00 / ¥30.00'), findsOneWidget);
      expect(find.textContaining('67%'), findsOneWidget);

      // 自定义每月预算（关联餐饮）：本月 60 / 200 = 30%。
      await notifier.addCustom(const CustomBudgetTrack(
        id: 'c-monthly',
        name: '餐饮月预算',
        amount: 200,
        period: 'monthly',
        categoryId: 1,
        categoryName: '餐饮',
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('budget-track-row-custom-c-monthly')),
          findsOneWidget);
      expect(find.textContaining('¥60.00 / ¥200.00'), findsOneWidget);
      expect(find.textContaining('30%'), findsOneWidget);
    });

    testWidgets('没有任何预算时保留原空态提示；右上角管理可进入自定义页', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final container = _container(prefs: {}, todayExpense: 0);
      addTearDown(container.dispose);
      await container.read(dailyBudgetProvider(1).future);
      await tester.pumpWidget(
          _app(container, const Scaffold(body: MintHomeCards())));
      await tester.pumpAndSettle();

      expect(find.text('预算追踪'), findsOneWidget);
      expect(find.text('还没有分类预算，点这里去设置'), findsOneWidget);
      expect(find.byKey(const ValueKey('budget-track-manage')),
          findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('budget-track-manage')));
      await tester.pumpAndSettle();
      expect(find.byType(BudgetTrackSettingsPage), findsOneWidget);
      expect(find.text('自定义预算追踪'), findsOneWidget);
    });
  });

  group('自定义预算配置页', () {
    testWidgets('可添加/删除自定义预算、关闭/恢复已有分类预算', (tester) async {
      SharedPreferences.setMockInitialValues({'daily_budget_1': 100.0});
      final cats = [
        CategoryBudgetUsage(
          budgetId: 11,
          categoryId: 1,
          categoryName: '餐饮',
          usage: BudgetUsage(used: 100, budget: 300, name: '餐饮月度'),
          statType: 'expense',
        ),
      ];
      final container = _container(
        prefs: {},
        todayExpense: 0,
        categoryBudgets: cats,
        categories: [_cat(1, '餐饮')],
      );
      addTearDown(container.dispose);
      await container.read(dailyBudgetProvider(1).future);
      await container.read(budgetTrackConfigProvider(1).future);
      await tester.pumpWidget(
          _app(container, const BudgetTrackSettingsPage()));
      await tester.pumpAndSettle();

      expect(find.text('自定义预算追踪'), findsOneWidget);
      expect(find.byKey(const ValueKey('budget-track-daily')), findsOneWidget);
      expect(find.byKey(const ValueKey('budget-track-cat-11')),
          findsOneWidget);

      // 关闭已有分类预算。
      await tester.ensureVisible(find.byKey(const ValueKey('budget-track-cat-11')));
      await tester.tap(find.byKey(const ValueKey('budget-track-cat-11')));
      await tester.pumpAndSettle();
      expect(
          container
              .read(budgetTrackConfigProvider(1))
              .valueOrNull!
              .hiddenCategoryBudgetIds,
          contains(11));

      // 添加自定义预算。
      await tester.ensureVisible(
          find.byKey(const ValueKey('budget-track-add-custom')));
      await tester.tap(find.byKey(const ValueKey('budget-track-add-custom')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('budget-track-custom-name')), '咖啡预算');
      await tester.enterText(
          find.byKey(const ValueKey('budget-track-custom-amount')), '30');
      await tester.tap(find.byKey(const ValueKey('budget-track-custom-save')));
      await tester.pumpAndSettle();

      final custom = container
          .read(budgetTrackConfigProvider(1))
          .valueOrNull!
          .customBudgets;
      expect(custom, hasLength(1));
      expect(custom.single.name, '咖啡预算');
      expect(custom.single.amount, 30);
      expect(custom.single.period, 'daily');
      expect(find.text('咖啡预算'), findsOneWidget);

      // 删除自定义预算。
      await tester.ensureVisible(
          find.byKey(ValueKey('budget-track-delete-${custom.single.id}')));
      await tester.tap(
          find.byKey(ValueKey('budget-track-delete-${custom.single.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('budget-track-delete-confirm')));
      await tester.pumpAndSettle();
      expect(
          container
              .read(budgetTrackConfigProvider(1))
              .valueOrNull!
              .customBudgets,
          isEmpty);
      expect(find.text('咖啡预算'), findsNothing);
    });
  });
}
