// v49：记账页优惠输入 + 保存链路 + 编辑回填/清空 + 同步登记。
// - 仅支出显示优惠入口（金额区域「优惠 / 已优惠 ¥X」小胶囊）；
// - 金额框填实付 19、优惠填 1 → amount=19、discountAmount=1（原价 20）；
// - 优惠非法输入被拦截；空输入清空为 0；
// - 编辑回填（TransactionEditUtils / copy）与清空；清空后库内为 NULL；
// - 优惠进入 change tracker 的 transaction_relation 实体（云同步）。
import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/pages/transaction/recording/bindings/amount_editor_sheet.dart';
import 'package:beecount/pages/transaction/transaction_editor_page.dart';
import 'package:beecount/providers.dart';
import 'package:beecount/utils/transaction_edit_utils.dart';
import 'package:beecount_business_ui/beecount_business_ui.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void discountTest(String name, Future<void> Function(WidgetTester) body) {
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

  Widget app(Widget home, {bool accountsEnabled = false}) => ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          repositoryProvider.overrideWithValue(repo),
          headerSkinsEnabledProvider.overrideWith((_) => true),
          headerSkinProvider.overrideWith((ref) => 'none'),
          skinAnimationEnabledProvider.overrideWith((ref) => false),
          currentLedgerProvider.overrideWith(
              (ref) => repo.watchLedger(ref.watch(currentLedgerIdProvider))),
          beecountCloudProviderInstance.overrideWith((ref) async => null),
          accountFeatureEnabledProvider
              .overrideWith((ref) async => accountsEnabled),
          currencyPickerRatesProvider
              .overrideWith((ref, base) => Stream.value({'USD': 7.2})),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('zh'),
          home: home,
        ),
      );

  Future<void> open(WidgetTester tester, Widget page,
      {bool accountsEnabled = false}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(app(accountsEnabled: accountsEnabled, Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: FilledButton(
            onPressed: () => Navigator.push(context,
                MaterialPageRoute<void>(builder: (_) => page)),
            child: const Text('打开记账'),
          ),
        ),
      ),
    )));
    await tester.tap(find.text('打开记账'));
    await tester.pumpAndSettle();
  }

  Future<void> key(WidgetTester tester, String digit) async {
    final finder = find.byKey(ValueKey('recording-key-$digit'));
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pump();
  }

  Future<void> category(WidgetTester tester, int id) async {
    final finder = find.byKey(ValueKey('recording-category-$id')).first;
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> openDiscountDialog(WidgetTester tester) async {
    final chip = find.byKey(const ValueKey('recording-discount'));
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('recording-discount-input')),
        findsOneWidget);
  }

  Future<void> enterDiscount(WidgetTester tester, String value) async {
    await tester.enterText(
        find.byKey(const ValueKey('recording-discount-input')), value);
    await tester.pump();
  }

  Future<void> confirmDiscount(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('recording-discount-confirm')));
    await tester.pumpAndSettle();
  }

  Future<void> cancelDiscount(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('recording-discount-cancel')));
    await tester.pumpAndSettle();
  }

  Finder discountChip() => find.byKey(const ValueKey('recording-discount'));

  discountTest('支出卡显示优惠入口；19 + 优惠 1 保存为 amount=19、discountAmount=1',
      (tester) async {
    await open(
        tester,
        const TransactionEditorPage(
            initialKind: 'expense', quickAdd: true));
    expect(discountChip(), findsOneWidget);
    expect(find.text('优惠'), findsOneWidget);

    await key(tester, '1');
    await key(tester, '9');
    await category(tester, foodId);

    await openDiscountDialog(tester);
    await enterDiscount(tester, '1');
    await confirmDiscount(tester);
    expect(discountChip(), findsOneWidget);
    expect(find.text('已优惠 ¥1'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('recording-save')));
    await tester.pumpAndSettle();
    final saved = (await db.select(db.transactions).get()).single;
    expect(saved.type, 'expense');
    expect(saved.amount, 19);
    expect(saved.discountAmount, 1);
    // 原价 = 实付 + 优惠 = 20（不在库里另存）。
    expect(saved.amount + saved.discountAmount!, 20);
    expect(tester.takeException(), isNull);
  });

  discountTest('收入 / 转账不显示优惠入口', (tester) async {
    await open(
        tester,
        const TransactionEditorPage(initialKind: 'income', quickAdd: true));
    expect(discountChip(), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    await open(
        tester,
        const TransactionEditorPage(initialKind: 'transfer', quickAdd: true));
    expect(discountChip(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  discountTest('优惠非法输入被拦截且弹窗不关闭；空输入清空为 0；小数保留有效位',
      (tester) async {
    await open(
        tester,
        const TransactionEditorPage(
            initialKind: 'expense', quickAdd: true));
    await key(tester, '5');
    await category(tester, foodId);

    await openDiscountDialog(tester);
    await enterDiscount(tester, 'abc');
    await confirmDiscount(tester);
    expect(find.byKey(const ValueKey('recording-discount-input')),
        findsOneWidget);
    expect(find.text('优惠金额格式不正确'), findsOneWidget);

    await enterDiscount(tester, '-2');
    await confirmDiscount(tester);
    expect(find.byKey(const ValueKey('recording-discount-input')),
        findsOneWidget);
    expect(find.text('优惠金额格式不正确'), findsOneWidget);

    // 取消不改变已填优惠（此时仍是 0）。
    await cancelDiscount(tester);
    expect(find.text('优惠'), findsOneWidget);

    // 合法小数 1.5 → 已优惠 ¥1.5。
    await openDiscountDialog(tester);
    await enterDiscount(tester, '1.5');
    await confirmDiscount(tester);
    expect(find.text('已优惠 ¥1.5'), findsOneWidget);

    // 空输入 → 视为 0 → 清空回「优惠」。
    await openDiscountDialog(tester);
    await enterDiscount(tester, '');
    await confirmDiscount(tester);
    expect(find.text('优惠'), findsOneWidget);
    expect(find.textContaining('已优惠'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('recording-save')));
    await tester.pumpAndSettle();
    final saved = (await db.select(db.transactions).get()).single;
    expect(saved.amount, 5);
    expect(saved.discountAmount ?? 0, 0);
    expect(tester.takeException(), isNull);
  });

  discountTest('新建带优惠进入 change tracker 的 transaction_relation 实体', (tester) async {
    await open(
        tester,
        const TransactionEditorPage(
            initialKind: 'expense', quickAdd: true));
    await key(tester, '1');
    await key(tester, '9');
    await category(tester, foodId);
    await openDiscountDialog(tester);
    await enterDiscount(tester, '1');
    await confirmDiscount(tester);
    await tester.tap(find.byKey(const ValueKey('recording-save')));
    await tester.pumpAndSettle();

    final saved = (await db.select(db.transactions).get()).single;
    expect(saved.syncId, isNotNull);
    final changes = await (db.select(db.localChanges)
          ..where((c) => c.entityType.equals('transaction_relation')))
        .get();
    expect(changes.length, 1);
    expect(changes.single.entitySyncId, saved.syncId);
    expect(changes.single.ledgerId, 1);
    expect(changes.single.action, 'upsert');
    expect(tester.takeException(), isNull);
  });

  discountTest('编辑已有优惠：回填「已优惠 ¥1」，清空保存后库内为 NULL 且登记同步',
      (tester) async {
    final id = await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 19,
      categoryId: foodId,
      happenedAt: DateTime(2026, 12, 27, 12),
      discountAmount: 1,
    );
    await open(
        tester,
        TransactionEditorPage(
            initialKind: 'expense',
            quickAdd: true,
            editingTransactionId: id,
            initialCategoryId: foodId,
            initialAmount: 19,
            initialDiscountAmount: 1,
            initialDate: DateTime(2026, 12, 27, 12)));
    expect(find.text('已优惠 ¥1'), findsOneWidget);

    await openDiscountDialog(tester);
    await enterDiscount(tester, '');
    await confirmDiscount(tester);
    expect(find.text('优惠'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('recording-save')));
    await tester.pumpAndSettle();
    final updated = await repo.getTransactionById(id);
    expect(updated, isNotNull);
    expect(updated!.amount, 19);
    expect(updated.discountAmount, isNull);
    final changes = await (db.select(db.localChanges)
          ..where((c) => c.entityType.equals('transaction_relation')))
        .get();
    expect(changes, isNotEmpty);
    expect(changes.last.action, 'upsert');
    expect(tester.takeException(), isNull);
  });

  discountTest('编辑入口（TransactionEditUtils）与复制页都回填 discountAmount', (tester) async {
    final id = await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 19,
      categoryId: foodId,
      happenedAt: DateTime(2026, 12, 27, 12),
      discountAmount: 1,
    );
    final tx = (await repo.getTransactionById(id))!;

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(app(Consumer(builder: (context, ref, _) {
      return Scaffold(
        body: Center(
          child: FilledButton(
            onPressed: () =>
                TransactionEditUtils.editTransaction(context, ref, tx, null),
            child: const Text('编辑'),
          ),
        ),
      );
    })));
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    final editor = tester.widget<AmountEditorSheet>(find.byType(AmountEditorSheet));
    expect(editor.initialDiscountAmount, 1);
    expect(find.text('已优惠 ¥1'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 复制页同样回填优惠（复制为新账时沿用）。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await open(
        tester,
        TransactionEditorPage.copy(source: tx, tagIds: const []));
    final copyEditor =
        tester.widget<AmountEditorSheet>(find.byType(AmountEditorSheet));
    expect(copyEditor.initialDiscountAmount, 1);
    expect(find.text('已优惠 ¥1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  discountTest('编辑带优惠支出 → 切收入保存：优惠清空为 NULL 且登记 relation 同步',
      (tester) async {
    final salaryId = await repo.createCategory(
        name: '工资', kind: 'income', icon: 'wallet', sortOrder: 0);
    final id = await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 19,
      categoryId: foodId,
      happenedAt: DateTime(2026, 12, 27, 12),
      discountAmount: 1,
    );
    final before = await (db.select(db.localChanges)
          ..where((c) => c.entityType.equals('transaction_relation')))
        .get();
    expect(before, isEmpty);
    await open(
        tester,
        TransactionEditorPage(
            initialKind: 'expense',
            quickAdd: true,
            editingTransactionId: id,
            initialCategoryId: foodId,
            initialAmount: 19,
            initialDiscountAmount: 1,
            initialDate: DateTime(2026, 12, 27, 12)));
    expect(find.text('已优惠 ¥1'), findsOneWidget);

    await tester.tap(find.text('收入'));
    await tester.pumpAndSettle();
    expect(find.text('放弃本次记账？'), findsNothing);
    await category(tester, salaryId);
    await tester.tap(find.byKey(const ValueKey('recording-save')));
    await tester.pumpAndSettle();

    final updated = await repo.getTransactionById(id);
    expect(updated, isNotNull);
    expect(updated!.type, 'income');
    expect(updated.amount, 19);
    expect(updated.discountAmount, isNull);
    final changes = (await (db.select(db.localChanges)
              ..where((c) => c.entityType.equals('transaction_relation')))
            .get())
        .where((c) => c.entitySyncId == updated.syncId)
        .toList();
    expect(changes, isNotEmpty);
    expect(changes.last.action, 'upsert');
    expect(tester.takeException(), isNull);
  });

  discountTest('编辑带优惠支出 → 切转账保存：优惠清空为 NULL 且登记 relation 同步',
      (tester) async {
    final cash =
        await repo.createAccount(ledgerId: 1, name: '现金', currency: 'CNY');
    final bank =
        await repo.createAccount(ledgerId: 1, name: '银行卡', currency: 'CNY');
    final id = await repo.addTransaction(
      ledgerId: 1,
      type: 'expense',
      amount: 19,
      categoryId: foodId,
      happenedAt: DateTime(2026, 12, 27, 12),
      discountAmount: 1,
    );
    final before = await (db.select(db.localChanges)
          ..where((c) => c.entityType.equals('transaction_relation')))
        .get();
    expect(before, isEmpty);
    await open(
        tester,
        TransactionEditorPage(
            initialKind: 'expense',
            quickAdd: true,
            editingTransactionId: id,
            initialCategoryId: foodId,
            initialAmount: 19,
            initialDiscountAmount: 1,
            initialDate: DateTime(2026, 12, 27, 12)),
        accountsEnabled: true);
    expect(find.text('已优惠 ¥1'), findsOneWidget);

    await tester.tap(find.text('转账'));
    await tester.pumpAndSettle();
    // 已有分类/优惠草稿 → 需确认放弃当前草稿再切转账。
    expect(find.text('放弃本次记账？'), findsOneWidget);
    await tester.tap(find.text('确定').last);
    await tester.pumpAndSettle();

    Finder pairRow(bool from) => find
        .descendant(
            of: find.byType(BeeTransferAccountPair),
            matching: find.byType(BeeMenuRow))
        .at(from ? 0 : 1);
    Future<void> pick(bool from, String name) async {
      await tester.ensureVisible(pairRow(from));
      await tester.tap(pairRow(from));
      await tester.pumpAndSettle();
      await tester.tap(find.text(name).last);
      await tester.pumpAndSettle();
    }

    await pick(true, '现金');
    await pick(false, '银行卡');
    if (tester
            .widget<Text>(find.byKey(const ValueKey('recording-amount')))
            .data ==
        '0.00') {
      await key(tester, '1');
      await key(tester, '9');
    }
    await tester.tap(find.byKey(const ValueKey('recording-save')));
    await tester.pumpAndSettle();

    final updated = await repo.getTransactionById(id);
    expect(updated, isNotNull);
    expect(updated!.type, 'transfer');
    expect(updated.discountAmount, isNull);
    expect(updated.accountId, cash);
    expect(updated.toAccountId, bank);
    final changes = (await (db.select(db.localChanges)
              ..where((c) => c.entityType.equals('transaction_relation')))
            .get())
        .where((c) => c.entitySyncId == updated.syncId)
        .toList();
    expect(changes, isNotEmpty);
    expect(changes.last.action, 'upsert');
    expect(tester.takeException(), isNull);
  });

  discountTest('金额卡片：外币折算 + 运算符 + 优惠时优惠胶囊只渲染一次',
      (tester) async {
    Future<int> countFor(
        {Widget? conversion, Widget? equals, Widget? hint}) async {
      await tester.pumpWidget(MaterialApp(
        theme: beeTheme(),
        home: Scaffold(
          body: RecordingNoteAmountCard(
            note: const Text('午餐'),
            amount: '19.00',
            symbol: r'$',
            conversion: conversion,
            equals: equals,
            hint: hint,
            discount: const SizedBox(
                key: ValueKey('discount-probe'), width: 20, height: 14),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      return find.byKey(const ValueKey('discount-probe')).evaluate().length;
    }

    // 折算 + 等于号同时存在：只挂在等于号行。
    expect(
        await countFor(
            conversion: const Text('≈ ¥136.80'), equals: const Text('20.00')),
        1);
    expect(find.text('≈ ¥136.80'), findsOneWidget);
    expect(find.text('20.00'), findsOneWidget);
    // 只有折算：挂在折算行。
    expect(await countFor(conversion: const Text('≈ ¥136.80')), 1);
    // 都没有：与提示同行。
    expect(await countFor(hint: const Text('支持 + - × ÷ 四则运算')), 1);
    // 都没有且无提示：仍只挂一次。
    expect(await countFor(), 1);
    expect(tester.takeException(), isNull);
  });
}
