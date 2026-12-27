/// v46.1 统计页「支付渠道分布」卡片 + 点渠道下钻付款账户分布。
import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/pages/main/analytics/widgets/analytics_channel.dart';
import 'package:beecount/providers.dart';
import 'package:beecount/utils/payment_channel_stats.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const shares = <ChannelShare>[
    (
      channel: 'wechat',
      total: 150,
      count: 2,
      accounts: [
        (accountId: 1, accountName: '招行信用卡', total: 100, count: 1),
        (accountId: null, accountName: null, total: 50, count: 1),
      ],
    ),
    (
      channel: 'alipay',
      total: 50,
      count: 1,
      accounts: [
        (accountId: 2, accountName: '花呗', total: 50, count: 1),
      ],
    ),
  ];

  Future<void> pumpCard(WidgetTester t,
      {List<ChannelShare> data = shares, Locale locale = const Locale('zh')}) async {
    await t.pumpWidget(ProviderScope(
      overrides: [currentLedgerCurrencyProvider.overrideWithValue('CNY')],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: beeTheme(brightness: Brightness.light),
        home: Scaffold(
            body: SingleChildScrollView(child: AnalyticsChannelCard(shares: data))),
      ),
    ));
    await t.pumpAndSettle();
  }

  testWidgets('渠道卡片展示各渠道金额与占比（相对渠道合计），无数据不渲染', (t) async {
    await pumpCard(t);
    expect(find.text('支付渠道分布'), findsOneWidget);
    expect(find.text('点渠道看账户分布'), findsOneWidget);
    expect(find.text('微信支付'), findsOneWidget);
    expect(find.text('支付宝'), findsOneWidget);
    expect(find.text('¥150'), findsOneWidget);
    expect(find.text('¥50'), findsOneWidget);
    expect(find.text('75.0%'), findsOneWidget);
    expect(find.text('25.0%'), findsOneWidget);

    await pumpCard(t, data: const []);
    expect(find.text('支付渠道分布'), findsNothing);
  });

  testWidgets('点渠道下钻：弹出该渠道下付款账户分布（含账户未识别桶）', (t) async {
    await pumpCard(t);
    await t.tap(find.byKey(const ValueKey('analytics-channel-wechat')));
    await t.pumpAndSettle();
    expect(find.text('微信支付 · 付款账户分布'), findsOneWidget);
    expect(find.text('招行信用卡'), findsOneWidget);
    expect(find.text('账户未识别'), findsOneWidget);
    expect(find.text('¥100'), findsOneWidget);
    expect(find.text('66.7%'), findsOneWidget);
    expect(find.text('¥50'), findsNWidgets(2)); // 背景卡片 1 + 下钻面板未识别桶 1
    expect(find.text('33.3%'), findsOneWidget);
    // 下钻面板不包含其它渠道的账户
    expect(find.text('花呗'), findsNothing);

    // 关闭后回到卡片，点另一个渠道看到自己的账户
    t.state<NavigatorState>(find.byType(Navigator).first).pop();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('analytics-channel-alipay')));
    await t.pumpAndSettle();
    expect(find.text('支付宝 · 付款账户分布'), findsOneWidget);
    expect(find.text('花呗'), findsOneWidget);
    expect(find.text('100.0%'), findsOneWidget);
  });
}
