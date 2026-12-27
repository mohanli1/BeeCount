import '../data/db.dart';
import '../data/payment_channels.dart';
import 'reimbursement_amounts.dart';

/// 某支付渠道下单个付款账户的汇总。
/// [accountName] 为 null 表示这笔有渠道但账户为空（"账户未识别"桶）。
typedef ChannelAccountShare = ({
  int? accountId,
  String? accountName,
  double total,
  int count,
});

/// 单个支付渠道的汇总（金额降序；accounts 金额降序，"账户未识别"垫底）。
typedef ChannelShare = ({
  String channel,
  double total,
  int count,
  List<ChannelAccountShare> accounts,
});

class _AccountAcc {
  _AccountAcc(this.accountId, this.accountName);
  final int? accountId;
  final String? accountName;
  double total = 0;
  int count = 0;
}

class _ChannelAcc {
  double total = 0;
  int count = 0;
  final Map<String, _AccountAcc> accounts = {};
}

/// 统计页「支付渠道分布」的聚合（纯函数，便于单测）。
///
/// 口径与分类统计一致：只看 [type]（expense / income）、跳过「不计收支」、
/// 金额走 [personalExpenseAmount] 且只计入 > 0 的部分；只统计记录了合法支付
/// 渠道的交易（旧数据 channel 为空不参与，不虚增"未记录"桶）。
List<ChannelShare> aggregatePaymentChannelStats(
  Iterable<({Transaction t, Account? account})> rows, {
  required String type,
}) {
  final channels = <String, _ChannelAcc>{};
  for (final row in rows) {
    final t = row.t;
    if (t.type != type) continue;
    if (t.excludeFromStats) continue;
    final channel = PaymentChannels.normalize(t.paymentChannel);
    if (channel == null) continue;
    final amount = personalExpenseAmount(t);
    if (amount <= 0) continue;

    final ch = channels.putIfAbsent(channel, _ChannelAcc.new);
    ch.total += amount;
    ch.count++;

    final name = row.account?.name;
    final hasName = name != null && name.trim().isNotEmpty;
    final key = hasName ? 'a:${row.account!.id}' : '__unrecognized__';
    final acc = ch.accounts.putIfAbsent(
        key,
        () => _AccountAcc(
            hasName ? row.account!.id : null, hasName ? name.trim() : null));
    acc.total += amount;
    acc.count++;
  }

  int channelRank(String key) {
    final i = PaymentChannels.all.indexOf(key);
    return i < 0 ? PaymentChannels.all.length : i;
  }

  final result = channels.entries.map((e) {
    final accounts = e.value.accounts.values
        .map((a) => (
              accountId: a.accountId,
              accountName: a.accountName,
              total: a.total,
              count: a.count,
            ))
        .toList()
      ..sort((a, b) {
        final byTotal = b.total.compareTo(a.total);
        if (byTotal != 0) return byTotal;
        // 同为 0/相等时：账户未识别垫底
        final aNone = a.accountName == null ? 1 : 0;
        final bNone = b.accountName == null ? 1 : 0;
        if (aNone != bNone) return aNone.compareTo(bNone);
        return (a.accountName ?? '').compareTo(b.accountName ?? '');
      });
    return (
      channel: e.key,
      total: e.value.total,
      count: e.value.count,
      accounts: accounts,
    );
  }).toList()
    ..sort((a, b) {
      final byTotal = b.total.compareTo(a.total);
      if (byTotal != 0) return byTotal;
      return channelRank(a.channel).compareTo(channelRank(b.channel));
    });
  return result;
}
