import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../../providers.dart';
import '../../../../utils/format_money.dart';
import '../../../../utils/payment_channel_label.dart';
import '../../../../utils/payment_channel_stats.dart';

/// 统计页「支付渠道分布」卡片（v46.1）。
///
/// 只展示当前周期内记录了支付渠道的交易；点某个渠道下钻到该渠道下的
/// 付款账户分布（含「账户未识别」桶）。无渠道数据时调用方不渲染本卡片。
class AnalyticsChannelCard extends ConsumerWidget {
  const AnalyticsChannelCard({super.key, required this.shares});

  final List<ChannelShare> shares;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (shares.isEmpty) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cards = BeeCardTheme.of(context);
    final hide = ref.watch(hideAmountsProvider);
    final base = ref.watch(currentLedgerCurrencyProvider);
    final total = shares.fold<double>(0, (sum, e) => sum + e.total);
    String money(double v) => hide
        ? '****'
        : formatDisplayAmount(v,
            signed: false, showCurrency: true, currencyCode: base);
    String pct(double v) =>
        total <= 0 ? '0%' : '${(v / total * 100).toStringAsFixed(1)}%';

    return BeeSurface(
      padding: const EdgeInsets.all(18),
      borderRadius: BorderRadius.circular(23),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Text(l.paymentChannelDistributionTitle,
                style:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(l.paymentChannelDistributionHint,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 10, color: theme.hintColor)),
          ),
        ]),
        const SizedBox(height: 6),
        for (var i = 0; i < shares.length; i++) ...[
          if (i > 0) Divider(height: 1, color: cards.divider),
          _ChannelRow(
            share: shares[i],
            label:
                paymentChannelLabel(l, shares[i].channel) ?? shares[i].channel,
            amountText: money(shares[i].total),
            percentText: pct(shares[i].total),
            fraction: total <= 0 ? 0 : shares[i].total / total,
            onTap: () => _openBreakdown(context, shares[i]),
          ),
        ],
      ]),
    );
  }

  void _openBreakdown(BuildContext context, ChannelShare share) {
    final l = AppLocalizations.of(context);
    final label = paymentChannelLabel(l, share.channel) ?? share.channel;
    showBeeSheet<void>(
      context,
      title: '$label · ${l.paymentChannelAccountBreakdown}',
      child: _ChannelBreakdownSheet(share: share),
    );
  }
}

class _ChannelRow extends StatelessWidget {
  const _ChannelRow({
    required this.share,
    required this.label,
    required this.amountText,
    required this.percentText,
    required this.fraction,
    required this.onTap,
  });

  final ChannelShare share;
  final String label, amountText, percentText;
  final double fraction;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cards = BeeCardTheme.of(context);
    return InkWell(
      key: ValueKey('analytics-channel-${share.channel}'),
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
                color: cards.soft, borderRadius: BorderRadius.circular(11)),
            child: Center(
                child: BeeLineIcon('Wallet',
                    size: 18, color: theme.colorScheme.onSurface)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Expanded(
                        child: Text(label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12))),
                    const SizedBox(width: 9),
                    Flexible(
                        child: Text(amountText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12))),
                  ]),
                  const SizedBox(height: 8),
                  ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                          value: fraction.clamp(0.0, 1.0),
                          minHeight: 3,
                          color: theme.colorScheme.primary,
                          backgroundColor: cards.soft)),
                ]),
          ),
          const SizedBox(width: 8),
          Text(percentText,
              style: TextStyle(fontSize: 10, color: theme.hintColor)),
          const SizedBox(width: 2),
          BeeLineIcon('ChevronRight', size: 14, color: theme.hintColor),
        ]),
      ),
    );
  }
}

/// 渠道下钻面板：该渠道下各付款账户的金额 / 占比 / 笔数。
class _ChannelBreakdownSheet extends ConsumerWidget {
  const _ChannelBreakdownSheet({required this.share});

  final ChannelShare share;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cards = BeeCardTheme.of(context);
    final hide = ref.watch(hideAmountsProvider);
    final base = ref.watch(currentLedgerCurrencyProvider);
    String money(double v) => hide
        ? '****'
        : formatDisplayAmount(v,
            signed: false, showCurrency: true, currencyCode: base);
    String pct(double v) =>
        share.total <= 0 ? '0%' : '${(v / share.total * 100).toStringAsFixed(1)}%';
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Text(money(share.total),
                  style: const TextStyle(
                      fontSize: 20, fontWeight: FontWeight.w600)),
            ),
            Text(l.paymentChannelTxCount(share.count),
                style: TextStyle(fontSize: 12, color: theme.hintColor)),
          ]),
          const SizedBox(height: 12),
          for (var i = 0; i < share.accounts.length; i++) ...[
            if (i > 0) Divider(height: 1, color: cards.divider),
            _AccountRow(
              account: share.accounts[i],
              amountText: money(share.accounts[i].total),
              percentText: pct(share.accounts[i].total),
              countText: l.paymentChannelTxCount(share.accounts[i].count),
              unrecognizedLabel: l.paymentChannelAccountUnrecognized,
            ),
          ],
        ]),
      ),
    );
  }
}

class _AccountRow extends StatelessWidget {
  const _AccountRow({
    required this.account,
    required this.amountText,
    required this.percentText,
    required this.countText,
    required this.unrecognizedLabel,
  });

  final ChannelAccountShare account;
  final String amountText, percentText, countText, unrecognizedLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cards = BeeCardTheme.of(context);
    final name = account.accountName;
    final recognized = name != null && name.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(children: [
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
              color: cards.soft, borderRadius: BorderRadius.circular(10)),
          child: Center(
              child: BeeLineIcon(
                  recognized ? 'CreditCard' : 'CircleAlert',
                  size: 15,
                  color: recognized
                      ? theme.colorScheme.onSurface
                      : theme.colorScheme.primary)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(recognized ? name : unrecognizedLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: recognized ? null : theme.colorScheme.primary)),
            const SizedBox(height: 2),
            Text(countText,
                style: TextStyle(fontSize: 10, color: theme.hintColor)),
          ]),
        ),
        const SizedBox(width: 8),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(amountText,
              style:
                  const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
          const SizedBox(height: 2),
          Text(percentText,
              style: TextStyle(fontSize: 10, color: theme.hintColor)),
        ]),
      ]),
    );
  }
}
