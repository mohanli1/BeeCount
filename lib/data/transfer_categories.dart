import '../l10n/app_localizations.dart';

/// 内置转账分类定义（8 条，全部是 `kind='transfer'` 的普通分类）。
///
/// 复用原有虚拟转账分类体系：legacy `transfer`（sortOrder=-1）继续作为
/// 未指定分类时的兜底，其余 7 条具名转账类型 sortOrder 0..6。
class TransferCategoryDefinition {
  const TransferCategoryDefinition({
    required this.key,
    required this.sortOrder,
    required this.icon,
    required this.name,
  });

  /// 稳定 seed key（只用于生成确定性 syncId，不随语言变化）。
  final String key;
  final int sortOrder;
  final String icon;
  final String name;
}

/// 按界面展示顺序返回 8 条内置转账分类定义。
List<TransferCategoryDefinition> transferCategoryDefinitions(
        AppLocalizations l10n) =>
    [
      TransferCategoryDefinition(
          key: 'transfer',
          sortOrder: -1,
          icon: 'swap_horiz',
          name: l10n.transferTitle),
      TransferCategoryDefinition(
          key: 'withdraw',
          sortOrder: 0,
          icon: 'account_balance_wallet',
          name: l10n.transferTypeWithdraw),
      TransferCategoryDefinition(
          key: 'cashout',
          sortOrder: 1,
          icon: 'payments',
          name: l10n.transferTypeCashOut),
      TransferCategoryDefinition(
          key: 'withdrawal',
          sortOrder: 2,
          icon: 'savings',
          name: l10n.transferTypeWithdrawal),
      TransferCategoryDefinition(
          key: 'deposit',
          sortOrder: 3,
          icon: 'account_balance',
          name: l10n.transferTypeDeposit),
      TransferCategoryDefinition(
          key: 'credit_card_repayment',
          sortOrder: 4,
          icon: 'credit_card',
          name: l10n.transferTypeCreditCardRepayment),
      TransferCategoryDefinition(
          key: 'investment_buy',
          sortOrder: 5,
          icon: 'trending_up',
          name: l10n.transferTypeInvestmentBuy),
      TransferCategoryDefinition(
          key: 'investment_redeem',
          sortOrder: 6,
          icon: 'trending_down',
          name: l10n.transferTypeInvestmentRedeem),
    ];
