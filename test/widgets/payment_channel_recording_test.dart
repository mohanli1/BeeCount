// v46.1 卡片布局（参考稿 `_buildReplicaLayout`）支付渠道入口：
// - 新建/编辑支出在胶囊行（默认账本之后、账户之前）显示「支付渠道」胶囊，可手动选择并随保存结果提交；
// - 选钱包账户自动补渠道（仅「自动识别」且用户未手改时），手改后不被覆盖；
// - 编辑旧数据（无渠道 + 钱包账户）不自动回填；
// - 转账/借贷不显示。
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
import 'package:beecount/providers/ui_state_providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  late BeeDatabase db;
  late LocalRepository repo;
  late int wechatId;
  late int cardId;

  setUp(() async {
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    repo = LocalRepository(db);
    await db.customStatement(
        "INSERT INTO ledgers (id, name, currency) VALUES (1, 'L', 'CNY')");
    wechatId = await repo.createAccount(ledgerId: 1, name: '微信零钱');
    cardId = await repo.createAccount(ledgerId: 1, name: '招行信用卡');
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
    String kind = 'expense',
    bool accountsEnabled = true,
    int? initialAccountId,
    String? initialPaymentChannel,
    double? initialAmount,
    void Function(AmountEditorResult)? onSubmit,
  }) =>
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          repositoryProvider.overrideWithValue(repo),
          currentLedgerProvider
              .overrideWith((ref) => Stream<Ledger?>.value(cnyLedger())),
          accountFeatureEnabledProvider.overrideWith((ref) async => true),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('zh'),
          home: Scaffold(
            body: AmountEditorSheet(
              key: ValueKey('editor-$kind-$initialAccountId-$initialPaymentChannel'),
              categoryName: '餐饮',
              initialDate: DateTime(2026, 12, 27),
              initialAmount: initialAmount,
              ledgerId: 1,
              cardLayout: true,
              transactionKind: kind,
              showAccountPicker: accountsEnabled,
              initialAccountId: initialAccountId,
              initialPaymentChannel: initialPaymentChannel,
              onSubmit: onSubmit ?? (_) {},
            ),
          ),
        ),
      );

  /// 账户选择会触发日志落盘（2s 定时器），测试结束前推进时间避免 pending timer。
  Future<void> flushTimers(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
  }

  Finder channelRow() => find.byKey(const ValueKey('recording-payment-channel'));
  Finder accountCapsule() => find.byKey(const ValueKey('recording-account'));

  Future<void> tapKey(WidgetTester t, String value) async {
    await t.tap(find.byKey(ValueKey('recording-key-$value')));
    await t.pump();
  }

  Future<void> pickChannel(WidgetTester t, String option) async {
    await t.tap(channelRow());
    await t.pumpAndSettle();
    await t.tap(find.byKey(ValueKey('recording-payment-channel-option-$option')));
    await t.pumpAndSettle();
  }

  Future<void> pickAccount(WidgetTester t, String name) async {
    await t.tap(accountCapsule());
    await t.pumpAndSettle();
    await t.tap(find.text(name).last);
    await t.pumpAndSettle();
  }

  testWidgets('新建支出卡片布局在胶囊行显示支付渠道，可手动选渠道并保存', (t) async {
    AmountEditorResult? result;
    await t.pumpWidget(host(onSubmit: (r) => result = r));
    await t.pumpAndSettle();

    expect(channelRow(), findsOneWidget);
    expect(find.text('支付渠道 · 自动识别'), findsOneWidget);

    await tapKey(t, '1');
    await tapKey(t, '2');
    await t.tap(channelRow());
    await t.pumpAndSettle();
    // 弹层选项齐全：自动识别 / 5 个渠道 / 不记录
    expect(find.text('支付渠道'), findsOneWidget);
    for (final label in ['自动识别', '微信支付', '支付宝', '云闪付', '美团支付', '京东支付', '不记录']) {
      expect(find.widgetWithText(ListTile, label), findsOneWidget);
    }
    await t.tap(find.byKey(
        const ValueKey('recording-payment-channel-option-alipay')));
    await t.pumpAndSettle();
    expect(find.text('支付渠道 · 支付宝'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('recording-save')));
    await t.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.amount, 12);
    expect(result!.paymentChannel, 'alipay');
    expect(result!.accountId, isNull);
    expect(t.takeException(), isNull);
    await flushTimers(t);
  });

  testWidgets('选钱包账户自动补渠道；手改渠道后换账户不覆盖', (t) async {
    AmountEditorResult? result;
    await t.pumpWidget(host(onSubmit: (r) => result = r));
    await t.pumpAndSettle();

    await tapKey(t, '5');
    // 选「微信零钱」→ 自动补 微信支付，并显示链路预览
    await pickAccount(t, '微信零钱');
    expect(find.text('支付渠道 · 微信支付 → 微信零钱'), findsOneWidget);

    // 手改成京东支付，再换回同一钱包账户：不再自动覆盖
    await pickChannel(t, 'jd');
    expect(find.text('支付渠道 · 京东支付 → 微信零钱'), findsOneWidget);
    await pickAccount(t, '微信零钱');
    expect(find.text('支付渠道 · 京东支付 → 微信零钱'), findsOneWidget);

    // 选非钱包账户不影响渠道；「自动识别」按当前钱包账户补渠道
    await pickAccount(t, '招行信用卡');
    expect(find.text('支付渠道 · 京东支付 → 招行信用卡'), findsOneWidget);
    await pickChannel(t, '__auto__');
    expect(find.text('支付渠道 · 自动识别'), findsOneWidget);

    await pickChannel(t, 'wechat');
    await pickAccount(t, '微信零钱');
    await t.tap(find.byKey(const ValueKey('recording-save')));
    await t.pumpAndSettle();
    expect(result!.paymentChannel, 'wechat');
    expect(result!.accountId, wechatId);
    await flushTimers(t);
  });

  testWidgets('选非钱包账户不自动补渠道', (t) async {
    await t.pumpWidget(host());
    await t.pumpAndSettle();
    await tapKey(t, '3');
    await pickAccount(t, '招行信用卡');
    expect(find.text('支付渠道 · 自动识别'), findsOneWidget);
    expect(t.takeException(), isNull);
    await flushTimers(t);
  });

  testWidgets('编辑旧数据（无渠道 + 钱包账户）不回填；已有渠道正常回显', (t) async {
    await t.pumpWidget(host(
      initialAccountId: wechatId,
      initialAmount: 20,
    ));
    await t.pumpAndSettle();
    // 旧数据：accountId 有值、paymentChannel 为空 → 显示自动识别，不偷偷补
    expect(find.text('支付渠道 · 自动识别'), findsOneWidget);

    await t.pumpWidget(host(
      initialAccountId: cardId,
      initialPaymentChannel: 'wechat',
      initialAmount: 20,
    ));
    await t.pumpAndSettle();
    expect(find.text('支付渠道 · 微信支付 → 招行信用卡'), findsOneWidget);
    expect(t.takeException(), isNull);
    await flushTimers(t);
  });

  testWidgets('转账/借贷卡片布局不显示支付渠道胶囊', (t) async {
    for (final kind in ['transfer', 'loan']) {
      await t.pumpWidget(host(kind: kind, accountsEnabled: true));
      await t.pumpAndSettle();
      expect(channelRow(), findsNothing, reason: kind);
      expect(find.textContaining('支付渠道'), findsNothing, reason: kind);
      expect(t.takeException(), isNull);
    }
    await flushTimers(t);
  });
}
