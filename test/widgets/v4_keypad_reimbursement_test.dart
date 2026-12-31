import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/pages/transaction/recording/bindings/amount_editor_sheet.dart';
import 'package:beecount/providers/database_providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  late BeeDatabase db;
  late LocalRepository repo;

  setUp(() {
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    repo = LocalRepository(db);
  });

  tearDown(() async => db.close());

  Ledger cnyLedger() => Ledger(
        id: 1,
        name: 'L',
        currency: 'CNY',
        type: 'personal',
        createdAt: DateTime(2026, 1, 1),
        myRole: 'owner',
        memberCount: 1,
        isShared: false,
        monthStartDay: 1,
      );

  Widget host({
    bool cardLayout = true,
    bool allowContinueAdding = false,
    double? initialAmount,
    int initialReimbursementStatus = 0,
    double initialReimbursedAmount = 0,
    void Function(AmountEditorResult)? onSubmit,
  }) =>
      ProviderScope(
        overrides: [
          repositoryProvider.overrideWithValue(repo),
          currentLedgerProvider
              .overrideWith((ref) => Stream<Ledger?>.value(cnyLedger())),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('zh'),
          home: Scaffold(
            body: AmountEditorSheet(
              categoryName: '餐饮',
              initialDate: DateTime(2026, 7, 12),
              initialAmount: initialAmount,
              ledgerId: 1,
              cardLayout: cardLayout,
              allowContinueAdding: allowContinueAdding,
              showAccountPicker: false,
              initialReimbursementStatus: initialReimbursementStatus,
              initialReimbursedAmount: initialReimbursedAmount,
              onSubmit: onSubmit ?? (_) {},
            ),
          ),
        ),
      );

  Finder key(String value) => find.byKey(ValueKey('recording-key-$value'));
  String amountText(WidgetTester tester) => tester
      .widget<Text>(find.byKey(const ValueKey('recording-amount')))
      .data!;

  Future<void> tapKey(WidgetTester tester, String value) async {
    await tester.tap(key(value));
    await tester.pump();
  }

  testWidgets('左侧参考稿键盘：1-2-3/4-5-6/7-8-9，运算符斜杠同列，末行 . 0 再记 保存', (tester) async {
    await db.customStatement(
        "INSERT INTO ledgers (id, name, currency) VALUES (1, 'L', 'CNY')");
    await tester.pumpWidget(host(allowContinueAdding: true));
    await tester.pumpAndSettle();

    final r1 = tester.getRect(key('1'));
    final r2 = tester.getRect(key('2'));
    final r3 = tester.getRect(key('3'));
    final r4 = tester.getRect(key('4'));
    final r5 = tester.getRect(key('5'));
    final r6 = tester.getRect(key('6'));
    final r7 = tester.getRect(key('7'));
    final r8 = tester.getRect(key('8'));
    final r9 = tester.getRect(key('9'));
    final dot = tester.getRect(key('.'));
    final zero = tester.getRect(key('0'));
    final backspace = tester.getRect(key('⌫'));
    final div = tester.getRect(key('÷'));
    final mul = tester.getRect(key('×'));
    final sub = tester.getRect(key('-'));
    final plus = tester.getRect(key('+'));
    final saveNext =
        tester.getRect(find.byKey(const ValueKey('recording-save-next')));
    final save = tester.getRect(find.byKey(const ValueKey('recording-save')));

    // 1-2-3 / 4-5-6 / 7-8-9 三行数字；每行 3 个宽数字键 + 1 个右列键。
    expect(r1.top, closeTo(r2.top, .01));
    expect(r2.top, closeTo(r3.top, .01));
    expect(r1.left, lessThan(r2.left));
    expect(r2.left, lessThan(r3.left));
    expect(r4.top, greaterThan(r1.top));
    expect(r7.top, greaterThan(r4.top));
    expect(r4.left, closeTo(r1.left, .01));
    expect(r7.left, closeTo(r1.left, .01));
    expect(r5.top, closeTo(r4.top, .01));
    expect(r8.top, closeTo(r7.top, .01));
    expect(r3.left, lessThan(backspace.left));
    // 退格在首行最右。
    expect(backspace.top, closeTo(r1.top, .01));
    // 第二行：+ / − 同处最右一列；第三行：× / ÷ 同处最右一列。
    expect(plus.top, closeTo(r4.top, .01));
    expect(sub.top, closeTo(plus.top, .01));
    expect(r6.left, lessThan(plus.left));
    expect(plus.left, lessThan(sub.left));
    expect(sub.right, closeTo(backspace.right, .01));
    expect(mul.top, closeTo(r7.top, .01));
    expect(div.top, closeTo(mul.top, .01));
    expect(r9.left, lessThan(mul.left));
    expect(mul.left, lessThan(div.left));
    expect(div.right, closeTo(backspace.right, .01));
    // 末行：. 0 再记 保存，保存跨右侧两列。
    expect(dot.top, closeTo(zero.top, .01));
    expect(dot.left, closeTo(r1.left, .01));
    expect(zero.left, greaterThan(dot.left));
    expect(saveNext.top, closeTo(dot.top, .01));
    expect(save.top, closeTo(dot.top, .01));
    expect(saveNext.left, greaterThan(zero.left));
    expect(save.left, greaterThan(saveNext.left));
    expect(save.right, closeTo(backspace.right, .01));
    expect(save.width, greaterThan(saveNext.width));
    expect(tester.getSize(key('1')).width,
        greaterThan(tester.getSize(key('+')).width));
    expect(tester.takeException(), isNull);
  });

  testWidgets('先数字再运算符后按退格：先删运算符并还原数字，再逐位删除', (tester) async {
    await db.customStatement(
        "INSERT INTO ledgers (id, name, currency) VALUES (1, 'L', 'CNY')");
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    await tapKey(tester, '1');
    await tapKey(tester, '2');
    expect(amountText(tester), '12.00');
    await tapKey(tester, '+');
    expect(amountText(tester), '12.00 + 0');

    await tapKey(tester, '⌫');
    expect(amountText(tester), '12.00',
        reason: '第一次退格先删除运算符并还原运算符前的数字');
    await tapKey(tester, '⌫');
    expect(amountText(tester), '1.00', reason: '继续退格逐位删除前一个数字');
    await tapKey(tester, '⌫');
    expect(amountText(tester), '0.00');

    // 乘法后输入了操作数：先删操作数位，归零后再删运算符
    await tapKey(tester, '5');
    await tapKey(tester, '×');
    await tapKey(tester, '3');
    expect(amountText(tester), '5.00 × 3');
    await tapKey(tester, '⌫');
    expect(amountText(tester), '5.00 × 0');
    await tapKey(tester, '⌫');
    expect(amountText(tester), '5.00');
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑已有报销中交易时回显报销行并原样提交', (tester) async {
    await db.customStatement(
        "INSERT INTO ledgers (id, name, currency) VALUES (1, 'L', 'CNY')");
    final submitted = <AmountEditorResult>[];
    await tester.pumpWidget(host(
        initialAmount: 88,
        initialReimbursementStatus: 1,
        initialReimbursedAmount: 0,
        onSubmit: (result) => submitted.add(result)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('recording-reimbursement')), findsOneWidget);
    expect(find.text('报销中'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('recording-reimbursed-amount')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('recording-save')));
    await tester.pumpAndSettle();
    expect(submitted.single.reimbursementStatus, 1);
    expect(submitted.single.reimbursedAmount, 0);
    expect(tester.takeException(), isNull);
  });
}
