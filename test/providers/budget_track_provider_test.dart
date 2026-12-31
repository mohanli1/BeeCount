import 'dart:convert';

import 'package:beecount/providers/budget_track_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('默认配置：追踪独立日预算、不隐藏任何分类预算、无自定义预算', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final config = await container.read(budgetTrackConfigProvider(1).future);
    expect(config.showDaily, isTrue);
    expect(config.hiddenCategoryBudgetIds, isEmpty);
    expect(config.customBudgets, isEmpty);
  });

  test('关闭独立日预算会持久化，且按账本隔离', () async {
    final container = ProviderContainer();
    await container.read(budgetTrackConfigProvider(1).future);
    await container.read(budgetTrackConfigProvider(2).future);
    await container
        .read(budgetTrackConfigProvider(1).notifier)
        .setShowDaily(false);
    expect(
        container.read(budgetTrackConfigProvider(1)).valueOrNull!.showDaily,
        isFalse);
    expect(
        container.read(budgetTrackConfigProvider(2)).valueOrNull!.showDaily,
        isTrue);

    final container2 = ProviderContainer();
    addTearDown(container2.dispose);
    final reloaded =
        await container2.read(budgetTrackConfigProvider(1).future);
    expect(reloaded.showDaily, isFalse);
    container.dispose();
  });

  test('分类预算可移除（隐藏）与重新添加（恢复），互不影响', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(budgetTrackConfigProvider(1).future);
    final notifier = container.read(budgetTrackConfigProvider(1).notifier);

    await notifier.setCategoryBudgetTracked(11, false);
    await notifier.setCategoryBudgetTracked(12, false);
    expect(
        container
            .read(budgetTrackConfigProvider(1))
            .valueOrNull!
            .hiddenCategoryBudgetIds,
        {11, 12});

    await notifier.setCategoryBudgetTracked(11, true);
    expect(
        container
            .read(budgetTrackConfigProvider(1))
            .valueOrNull!
            .hiddenCategoryBudgetIds,
        {12});
  });

  test('自定义预算：添加/编辑/删除并持久化到新容器', () async {
    final container = ProviderContainer();
    await container.read(budgetTrackConfigProvider(7).future);
    final notifier = container.read(budgetTrackConfigProvider(7).notifier);

    const item = CustomBudgetTrack(
      id: 'custom-1',
      name: '餐饮日预算',
      amount: 60,
      period: 'daily',
      categoryId: 12,
      categoryName: '餐饮',
    );
    await notifier.addCustom(item);
    expect(
        container.read(budgetTrackConfigProvider(7)).valueOrNull!.customBudgets,
        [item]);

    await notifier.updateCustom(
        item.copyWith(amount: 75, period: 'monthly', name: '餐饮月度'));
    final updated =
        container.read(budgetTrackConfigProvider(7)).valueOrNull!.customBudgets;
    expect(updated, hasLength(1));
    expect(updated.single.amount, 75);
    expect(updated.single.isMonthly, isTrue);
    expect(updated.single.name, '餐饮月度');

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(BudgetTrackConfigNotifier.keyFor(7));
    expect(raw, isNotNull);
    final decoded = jsonDecode(raw!) as Map<String, dynamic>;
    expect((decoded['customBudgets'] as List).single['period'], 'monthly');

    final container2 = ProviderContainer();
    addTearDown(container2.dispose);
    final reloaded =
        await container2.read(budgetTrackConfigProvider(7).future);
    expect(reloaded.customBudgets.single.name, '餐饮月度');
    expect(reloaded.customBudgets.single.amount, 75);

    await container
        .read(budgetTrackConfigProvider(7).notifier)
        .removeCustom('custom-1');
    expect(
        container.read(budgetTrackConfigProvider(7)).valueOrNull!.customBudgets,
        isEmpty);
    container.dispose();
  });

  test('损坏的本地 JSON 回退默认配置', () async {
    SharedPreferences.setMockInitialValues({
      BudgetTrackConfigNotifier.keyFor(3): '{not-json',
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final config = await container.read(budgetTrackConfigProvider(3).future);
    expect(config.showDaily, isTrue);
    expect(config.hiddenCategoryBudgetIds, isEmpty);
    expect(config.customBudgets, isEmpty);
  });

  test('fromJson 过滤无效自定义预算并兼容数字/字符串', () {
    final config = BudgetTrackConfig.fromJson({
      'showDaily': false,
      'hiddenCategoryBudgetIds': [3, '4', -1, 'bad'],
      'customBudgets': [
        {'id': 'a', 'name': '早餐', 'amount': 20, 'period': 'daily'},
        {
          'id': 'b',
          'name': '交通月预算',
          'amount': '150.5',
          'period': 'monthly',
          'categoryId': '9',
          'categoryName': '交通',
        },
        {'id': '', 'name': '无效', 'amount': 10},
        {'id': 'c', 'name': '', 'amount': 10},
        {'id': 'd', 'name': '金额无效', 'amount': 0},
      ],
    });
    expect(config.showDaily, isFalse);
    expect(config.hiddenCategoryBudgetIds, {3, 4});
    expect(config.customBudgets.map((e) => e.id), ['a', 'b']);
    expect(config.customBudgets[1].amount, 150.5);
    expect(config.customBudgets[1].isMonthly, isTrue);
    expect(config.customBudgets[1].categoryId, 9);
    expect(config.customBudgets[1].categoryName, '交通');
  });
}
