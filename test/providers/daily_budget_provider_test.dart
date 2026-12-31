import 'package:beecount/providers/daily_budget_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('未设置时返回 null（调用方回退到月预算折算）', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(dailyBudgetProvider(1).future);
    expect(container.read(dailyBudgetProvider(1)).valueOrNull, isNull);
  });

  test('设置后可以读回，且值为正数', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(dailyBudgetProvider(1).future);
    await container.read(dailyBudgetProvider(1).notifier).set(46);
    expect(container.read(dailyBudgetProvider(1)).valueOrNull, 46.0);
  });

  test('不同账本互相隔离', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(dailyBudgetProvider(1).future);
    await container.read(dailyBudgetProvider(2).future);
    await container.read(dailyBudgetProvider(1).notifier).set(46);
    expect(container.read(dailyBudgetProvider(1)).valueOrNull, 46.0);
    expect(container.read(dailyBudgetProvider(2)).valueOrNull, isNull);
  });

  test('持久化到 SharedPreferences，新容器也能读到', () async {
    final container = ProviderContainer();
    await container.read(dailyBudgetProvider(7).future);
    await container.read(dailyBudgetProvider(7).notifier).set(88.5);
    container.dispose();

    final container2 = ProviderContainer();
    addTearDown(container2.dispose);
    await container2.read(dailyBudgetProvider(7).future);
    expect(container2.read(dailyBudgetProvider(7)).valueOrNull, 88.5);
  });

  test('清除（set null）后回退为 null', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(dailyBudgetProvider(1).future);
    await container.read(dailyBudgetProvider(1).notifier).set(46);
    await container.read(dailyBudgetProvider(1).notifier).set(null);
    expect(container.read(dailyBudgetProvider(1)).valueOrNull, isNull);
  });

  test('设置 <=0 视为清除', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(dailyBudgetProvider(1).future);
    await container.read(dailyBudgetProvider(1).notifier).set(0);
    expect(container.read(dailyBudgetProvider(1)).valueOrNull, isNull);
  });

  group('日预算绑定分类', () {
    test('未设置时返回 null（表示统计全部支出）', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(dailyBudgetCategoryProvider(1).future);
      expect(
          container.read(dailyBudgetCategoryProvider(1)).valueOrNull, isNull);
    });

    test('设置后可以读回分类 id', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(dailyBudgetCategoryProvider(1).future);
      await container.read(dailyBudgetCategoryProvider(1).notifier).set(42);
      expect(container.read(dailyBudgetCategoryProvider(1)).valueOrNull, 42);
    });

    test('金额与分类互不影响，可分别清除', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(dailyBudgetProvider(1).future);
      await container.read(dailyBudgetCategoryProvider(1).future);
      await container.read(dailyBudgetProvider(1).notifier).set(50);
      await container.read(dailyBudgetCategoryProvider(1).notifier).set(42);

      await container.read(dailyBudgetProvider(1).notifier).set(null);
      // 金额清除后分类仍在：此时回退为「该分类月预算 ÷ 天数」
      expect(container.read(dailyBudgetProvider(1)).valueOrNull, isNull);
      expect(container.read(dailyBudgetCategoryProvider(1)).valueOrNull, 42);
    });

    test('清除分类（set null）后回退为全部支出', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(dailyBudgetCategoryProvider(1).future);
      await container.read(dailyBudgetCategoryProvider(1).notifier).set(42);
      await container.read(dailyBudgetCategoryProvider(1).notifier).set(null);
      expect(
          container.read(dailyBudgetCategoryProvider(1)).valueOrNull, isNull);
    });

    test('不同账本的分类互不影响', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(dailyBudgetCategoryProvider(1).future);
      await container.read(dailyBudgetCategoryProvider(2).future);
      await container.read(dailyBudgetCategoryProvider(1).notifier).set(42);
      expect(container.read(dailyBudgetCategoryProvider(1)).valueOrNull, 42);
      expect(
          container.read(dailyBudgetCategoryProvider(2)).valueOrNull, isNull);
    });
  });
}
