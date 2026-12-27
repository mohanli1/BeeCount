/// v46.1 统计页「支付渠道分布」聚合口径 + 图表数据加载。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/pages/main/analytics/bindings/analytics_data.dart';
import 'package:beecount/utils/payment_channel_stats.dart';
import 'package:beecount/utils/reimbursement_amounts.dart';

Transaction _tx({
  required String type,
  required double amount,
  int? accountId,
  String? paymentChannel,
  bool excludeFromStats = false,
  int reimbursementStatus = 0,
  double? reimbursedAmount,
  DateTime? happenedAt,
}) =>
    Transaction(
      id: 1,
      ledgerId: 1,
      type: type,
      amount: amount,
      accountId: accountId,
      happenedAt: happenedAt ?? DateTime(2026, 12, 27),
      excludeFromStats: excludeFromStats,
      excludeFromBudget: false,
      reimbursementStatus: reimbursementStatus,
      reimbursedAmount: reimbursedAmount,
      paymentChannel: paymentChannel,
    );

Account _acc(int id, String name) => Account(
    id: id,
    ledgerId: 1,
    name: name,
    type: 'cash',
    currency: 'CNY',
    initialBalance: 0,
    sortOrder: 0,
    hidden: false);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('aggregatePaymentChannelStats 纯聚合', () {
    test('按渠道汇总金额/笔数，渠道内按账户拆分（含账户未识别桶）', () {
      final rows = <({Transaction t, Account? account})>[
        (
          t: _tx(type: 'expense', amount: 100, accountId: 1, paymentChannel: 'wechat'),
          account: _acc(1, '招行信用卡')
        ),
        (
          t: _tx(type: 'expense', amount: 50, accountId: 1, paymentChannel: 'wechat'),
          account: _acc(1, '招行信用卡')
        ),
        (
          t: _tx(type: 'expense', amount: 30, accountId: null, paymentChannel: 'wechat'),
          account: null
        ),
        (
          t: _tx(type: 'expense', amount: 80, accountId: 2, paymentChannel: '支付宝'),
          account: _acc(2, '花呗')
        ),
      ];

      final shares = aggregatePaymentChannelStats(rows, type: 'expense');
      expect(shares.map((e) => e.channel), ['wechat', 'alipay']);
      final wechat = shares.first;
      expect(wechat.total, 180);
      expect(wechat.count, 3);
      expect(wechat.accounts.map((a) => (a.accountName, a.total, a.count)), [
        ('招行信用卡', 150, 2),
        (null, 30, 1), // 账户未识别垫底
      ]);
      final alipay = shares.last;
      expect(alipay.total, 80);
      expect(alipay.accounts.single.accountName, '花呗');
    });

    test('只统计同类型、有效渠道、计入收支、personalExpenseAmount>0 的交易', () {
      final rows = <({Transaction t, Account? account})>[
        (
          t: _tx(type: 'expense', amount: 100, accountId: 1, paymentChannel: 'wechat'),
          account: _acc(1, '招行信用卡')
        ),
        // 收入 → 不计入支出视角
        (
          t: _tx(type: 'income', amount: 200, accountId: 1, paymentChannel: 'wechat'),
          account: _acc(1, '招行信用卡')
        ),
        // 不计收支
        (
          t: _tx(
              type: 'expense',
              amount: 40,
              paymentChannel: 'wechat',
              excludeFromStats: true),
          account: null
        ),
        // 报销中 → 个人支出 0
        (
          t: _tx(
              type: 'expense',
              amount: 60,
              paymentChannel: 'wechat',
              reimbursementStatus: ReimbursementStatus.pending),
          account: null
        ),
        // 旧数据无渠道 → 不参与
        (
          t: _tx(type: 'expense', amount: 70, paymentChannel: null),
          account: _acc(1, '招行信用卡')
        ),
        // 非法渠道 → 不参与
        (
          t: _tx(type: 'expense', amount: 20, paymentChannel: '不存在'),
          account: _acc(1, '招行信用卡')
        ),
      ];

      final expense = aggregatePaymentChannelStats(rows, type: 'expense');
      expect(expense, hasLength(1));
      expect(expense.single.total, 100);
      expect(expense.single.count, 1);

      final income = aggregatePaymentChannelStats(rows, type: 'income');
      expect(income, hasLength(1));
      expect(income.single.total, 200);
      expect(income.single.count, 1);
    });

    test('无渠道数据 → 空列表', () {
      final rows = <({Transaction t, Account? account})>[
        (
          t: _tx(type: 'expense', amount: 30, paymentChannel: null),
          account: _acc(1, '招行信用卡')
        ),
      ];
      expect(aggregatePaymentChannelStats(rows, type: 'expense'), isEmpty);
    });
  });

  group('loadAnalyticsData.channelShares 真实仓库', () {
    late BeeDatabase db;
    late LocalRepository repo;
    late int ledgerId;
    late int cardId;

    setUp(() async {
      SharedPreferences.setMockInitialValues({'auto_sync': false});
      db = BeeDatabase.forTesting(NativeDatabase.memory());
      repo = LocalRepository(db);
      ledgerId = await repo.createLedger(name: '渠道统计', currency: 'CNY');
      await repo.createCategory(name: '餐饮', kind: 'expense');
      cardId = await repo.createAccount(
          ledgerId: ledgerId, name: '招行信用卡', type: 'credit_card');
      final at = DateTime(2026, 12, 10, 12);
      await repo.addTransaction(
          ledgerId: ledgerId,
          type: 'expense',
          amount: 100,
          accountId: cardId,
          happenedAt: at,
          note: '微信→招行',
          paymentChannel: 'wechat');
      await repo.addTransaction(
          ledgerId: ledgerId,
          type: 'expense',
          amount: 40,
          accountId: null,
          happenedAt: at,
          note: '账户未识别',
          paymentChannel: 'wechat');
      await repo.addTransaction(
          ledgerId: ledgerId,
          type: 'expense',
          amount: 60,
          accountId: null,
          happenedAt: at,
          note: '旧数据无渠道');
      await repo.addTransaction(
          ledgerId: ledgerId,
          type: 'income',
          amount: 300,
          accountId: null,
          happenedAt: at,
          note: '支付宝退款',
          paymentChannel: 'alipay');
    });

    tearDown(() async => db.close());

    test('支出视角：wechat 140（招行 100 + 未识别 40），不混入无渠道旧数据', () async {
      final r = await loadAnalyticsData(repo,
          ledgerId: ledgerId,
          scope: 'month',
          type: 'expense',
          selMonth: DateTime(2026, 12),
          startDay: 1,
          clock: DateTime(2026, 12, 27));
      expect(r.channelShares, hasLength(1));
      final wx = r.channelShares.single;
      expect(wx.channel, 'wechat');
      expect(wx.total, 140);
      expect(wx.count, 2);
      expect(wx.accounts, hasLength(2));
      expect(wx.accounts.first.accountName, '招行信用卡');
      expect(wx.accounts.first.total, 100);
      expect(wx.accounts.last.accountName, isNull);
      expect(wx.accounts.last.total, 40);
    });

    test('收入视角：alipay 300；结余视角不含渠道分布', () async {
      final income = await loadAnalyticsData(repo,
          ledgerId: ledgerId,
          scope: 'month',
          type: 'income',
          selMonth: DateTime(2026, 12),
          startDay: 1,
          clock: DateTime(2026, 12, 27));
      expect(income.channelShares.single.channel, 'alipay');
      expect(income.channelShares.single.total, 300);

      final balance = await loadAnalyticsData(repo,
          ledgerId: ledgerId,
          scope: 'month',
          type: 'balance',
          selMonth: DateTime(2026, 12),
          startDay: 1,
          clock: DateTime(2026, 12, 27));
      expect(balance.channelShares, isEmpty);
    });

    test('无渠道数据的旧账本 → channelShares 为空', () async {
      final oldLedger = await repo.createLedger(name: '旧账本', currency: 'CNY');
      final r = await loadAnalyticsData(repo,
          ledgerId: oldLedger,
          scope: 'month',
          type: 'expense',
          selMonth: DateTime(2026, 12),
          startDay: 1,
          clock: DateTime(2026, 12, 27));
      expect(r.channelShares, isEmpty);
    });
  });
}
