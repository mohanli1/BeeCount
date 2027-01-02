// v49 卡片布局（参考稿 `_buildReplicaLayout`）支付渠道 + 账户合并胶囊：
// - 新建/编辑支出在胶囊行（默认账本之后）显示「渠道 logo · 账户 logo」紧凑胶囊（不显示文字），
//   左侧点开渠道弹层、右侧点开账户弹层，可手动选择并随保存结果提交；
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
import 'package:beecount/utils/account_type_utils.dart';
import 'package:beecount/widgets/payment_route_logos.dart';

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

  /// v49：第二行改为「渠道 logo · 账户 logo」合并胶囊，不显示文字；
  /// 断言路由组件状态与 Tooltip 完整文案（支付渠道 · 链路预览）。
  PaymentRouteLogos route(WidgetTester t) =>
      t.widget<PaymentRouteLogos>(find.byType(PaymentRouteLogos));

  void expectRoute(WidgetTester t, String? channel, String? accountName,
      String tooltip) {
    final r = route(t);
    expect(r.channel, channel);
    expect(r.accountName, accountName);
    expect(find.byTooltip(tooltip), findsOneWidget);
  }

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
    expectRoute(t, null, null, '支付渠道 · 自动识别');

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
    expectRoute(t, 'alipay', null, '支付渠道 · 支付宝');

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
    expectRoute(t, 'wechat', '微信零钱', '支付渠道 · 微信支付 → 微信零钱');

    // 手改成京东支付，再换回同一钱包账户：不再自动覆盖
    await pickChannel(t, 'jd');
    expectRoute(t, 'jd', '微信零钱', '支付渠道 · 京东支付 → 微信零钱');
    await pickAccount(t, '微信零钱');
    expectRoute(t, 'jd', '微信零钱', '支付渠道 · 京东支付 → 微信零钱');

    // 选非钱包账户不影响渠道；「自动识别」按当前钱包账户补渠道
    await pickAccount(t, '招行信用卡');
    expectRoute(t, 'jd', '招行信用卡', '支付渠道 · 京东支付 → 招行信用卡');
    await pickChannel(t, '__auto__');
    expectRoute(t, null, '招行信用卡', '支付渠道 · 自动识别');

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
    expectRoute(t, null, '招行信用卡', '支付渠道 · 自动识别');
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
    expectRoute(t, null, '微信零钱', '支付渠道 · 自动识别');

    await t.pumpWidget(host(
      initialAccountId: cardId,
      initialPaymentChannel: 'wechat',
      initialAmount: 20,
    ));
    await t.pumpAndSettle();
    expectRoute(t, 'wechat', '招行信用卡', '支付渠道 · 微信支付 → 招行信用卡');
    expect(t.takeException(), isNull);
    await flushTimers(t);
  });

  testWidgets('渠道与账户同图标（微信支付 → 微信零钱）合并为一个 logo，左右触区仍分别打开弹层',
      (t) async {
    await t.pumpWidget(host(
        initialAccountId: wechatId,
        initialPaymentChannel: 'wechat',
        initialAmount: 12));
    await t.pumpAndSettle();
    // 只渲染一个图标、没有分隔圆点。
    expect(find.byKey(const ValueKey('recording-payment-channel-logo')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('recording-account-logo')), findsNothing);
    expect(find.byKey(const ValueKey('recording-payment-route-dot')),
        findsNothing);
    // 左右两个触区仍并排存在，且各不小于 36×36。
    final channelRect = t.getRect(channelRow());
    final accountRect = t.getRect(accountCapsule());
    expect(channelRect.width, greaterThanOrEqualTo(36));
    expect(accountRect.width, greaterThanOrEqualTo(36));
    expect(channelRect.height, greaterThanOrEqualTo(36));
    expect(accountRect.height, greaterThanOrEqualTo(36));
    expect(channelRect.right, closeTo(accountRect.left, .01));

    // 左侧触区打开渠道弹层，选择同一渠道后保持合并。
    await t.tap(channelRow());
    await t.pumpAndSettle();
    expect(find.text('支付渠道'), findsOneWidget);
    await t
        .tap(find.byKey(const ValueKey('recording-payment-channel-option-wechat')));
    await t.pumpAndSettle();
    expectRoute(t, 'wechat', '微信零钱', '支付渠道 · 微信支付 → 微信零钱');
    expect(find.byKey(const ValueKey('recording-payment-channel-logo')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('recording-account-logo')), findsNothing);

    // 右侧触区打开账户弹层，仍可切换账户。
    await t.tap(accountCapsule());
    await t.pumpAndSettle();
    expect(find.text('微信零钱'), findsWidgets);
    await t.tap(find.text('招行信用卡').last);
    await t.pumpAndSettle();
    expectRoute(t, 'wechat', '招行信用卡', '支付渠道 · 微信支付 → 招行信用卡');
    // 图标不同时恢复双 logo + 圆点。
    expect(find.byKey(const ValueKey('recording-payment-channel-logo')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('recording-account-logo')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('recording-payment-route-dot')),
        findsOneWidget);
    expect(t.takeException(), isNull);
    await flushTimers(t);
  });

  testWidgets('选中有显式图标的账户时，记账页链路透传 accountType/accountIcon 且图标优先',
      (t) async {
    await repo
        .updateAccount(cardId, icon: 'brand:cmb', type: 'credit_card');
    await t.pumpWidget(host(initialAccountId: cardId, initialAmount: 12));
    await t.pumpAndSettle();
    final r = route(t);
    expect(r.accountType, 'credit_card');
    expect(r.accountIcon, 'brand:cmb');
    final logo = find.byKey(const ValueKey('recording-account-logo'));
    expect(logo, findsOneWidget);
    final icon = t.widget<AccountTypeIcon>(find.descendant(
        of: logo, matching: find.byType(AccountTypeIcon)));
    expect(icon.icon, 'brand:cmb');
    expect(icon.size, 20);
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
