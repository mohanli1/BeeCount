import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../data/db.dart' as db;
import '../../../l10n/app_localizations.dart';
import '../dialogs/app_dialogs.dart';
import 'package:beecount_ui/beecount_ui.dart';
import '../../../utils/payment_channel_label.dart';
import 'package:beecount_business_ui/beecount_business_ui.dart';
import '../resources/bindings/recording_category_icon.dart';
import '../../../utils/currencies.dart';
import '../../../providers/database_providers.dart';
import '../../../providers/theme_providers.dart';
import '../../../utils/format_money.dart';
import '../../../widgets/payment_route_logos.dart';
import 'bindings/transaction_row_labels.dart';

class TransactionListItem extends ConsumerWidget {
  final IconData icon;
  final db.Category? category; // 可选的分类对象，用于显示自定义图标
  final String title;
  final double amount;

  /// v30 多币种:交易原币种(null/等于账本本位币 → 维持无符号纯数字;
  /// 外币 → 金额前显示其币种符号,如 JP¥/US$,一眼区分原币)。
  final String? currencyCode;
  final String? baseCurrencyCode;
  final bool alwaysShowCurrency;

  /// v30 多币种:折账本本位币快照。外币交易在金额右下角显示 ≈ 折算小字(反馈13)。
  final double? nativeAmount;
  final double? horizontalInset;
  final bool isExpense; // 决定正负号
  final bool isTransfer; // 是否为转账（转账不显示正负号）
  /// Account history: -1 out, 1 in, 0 same account. Other lists stay neutral.
  final int? transferDirection;
  final bool? hide; // 改为可选,null时使用全局状态
  final VoidCallback? onTap;
  final GestureLongPressStartCallback? onLongPressStart;
  final VoidCallback? onCategoryTap; // 点击分类图标/名称的回调
  final String? categoryName; // 分类名称，用于显示
  final String? ledgerName; // 账本名称（仅"全部账本"模式下显示标签）
  final FutureOr<void> Function()? onDelete; // 删除回调

  /// V0.9.24：报销单流水删除确认文案（不传则用通用删除确认框）。
  final String? deleteConfirmTitle;
  final String? deleteConfirmMessage;
  final String? accountName; // 账户名称，用于显示
  /// 账户类型与显式自定义图标（`accounts.type` / `accounts.icon`），透传给
  /// 支付链路 logo；为空时按 [accountName] 关键词映射。
  final String? accountType;
  final String? accountIcon;
  /// v46 支付渠道稳定 key（null = 旧数据/未记录，不显示徽标）。
  final String? paymentChannel;

  /// 优惠金额（原价 − 实付）；仅支出且 > 0 时在金额左侧显示「已优惠」标签。
  final double? discountAmount;
  final DateTime? happenedAt; // 交易时间，用于显示时分

  // 批量选择模式相关
  final bool isSelectionMode; // 是否处于选择模式
  final bool isSelected; // 是否被选中
  final VoidCallback? onSelectionChanged; // 选中状态改变回调
  final bool showFullDate; // 是否显示完整日期（年-月-日 时:分）

  // 标签相关
  final List<({int id, String name, String? color})>? tags; // 关联的标签
  final void Function(int tagId, String tagName)? onTagTap; // 点击标签回调

  // 附件相关
  final int attachmentCount; // 附件数量
  final VoidCallback? onAttachmentTap; // 点击附件图标回调

  final bool excludeFromStats; // 不计入收支:第二行显示「不计收支」标签
  final bool excludeFromBudget; // 不计入预算:第二行显示「不计预算」标签

  /// v43 退款关联：原账单在列表中直接显示「已退款 / 已全额退款」。
  final bool isRefunded;
  final bool isFullyRefunded;

  /// v44 关联标记：报销中/已报销/报销到账/退款到账/借入借出等直接显示在流水上。
  final List<String> linkLabels;

  const TransactionListItem({
    super.key,
    required this.icon,
    this.category,
    required this.title,
    required this.amount,
    this.currencyCode,
    this.baseCurrencyCode,
    this.alwaysShowCurrency = false,
    this.nativeAmount,
    this.horizontalInset,
    required this.isExpense,
    this.isTransfer = false,
    this.transferDirection,
    this.hide,
    this.onTap,
    this.onLongPressStart,
    this.onCategoryTap,
    this.categoryName,
    this.ledgerName,
    this.onDelete,
    this.accountName,
    this.accountType,
    this.accountIcon,
    this.paymentChannel,
    this.discountAmount,
    this.happenedAt,
    this.isSelectionMode = false,
    this.isSelected = false,
    this.onSelectionChanged,
    this.showFullDate = false,
    this.tags,
    this.onTagTap,
    this.attachmentCount = 0,
    this.onAttachmentTap,
    this.excludeFromStats = false,
    this.excludeFromBudget = false,
    this.isRefunded = false,
    this.isFullyRefunded = false,
    this.linkLabels = const [],
    this.deleteConfirmTitle,
    this.deleteConfirmMessage,
  });

  Color _tagColor(String? value, BuildContext context) {
    if (value == null) return Theme.of(context).colorScheme.primary;
    final hex = value.replaceFirst('#', '');
    final parsed = int.tryParse(hex.length == 6 ? 'ff$hex' : hex, radix: 16);
    return parsed == null
        ? Theme.of(context).colorScheme.primary
        : Color(parsed);
  }

  /// v46.2 账户行完整文案（字段弹层、读屏、长按提示用）：
  /// 有渠道 → `支付宝 → 招商银行信用卡`；有渠道但账户为空 → `支付宝 → 账户未识别`；
  /// 无渠道保持原 accountName（旧数据零回归）。列表里展示的是图标链
  /// （`[渠道 logo] · [账户 logo]`），这段文字不直接显示在副标题行。
  String? _displayAccount(AppLocalizations l10n) {
    // 转账不参与支付渠道链路，保留原账户文字。
    if (isTransfer) return accountName;
    final ch = paymentChannel;
    if (ch == null || ch.isEmpty) return accountName;
    return paymentChannelRouteText(
      l10n,
      channel: ch,
      accountName: accountName,
      accountFallback: l10n.paymentChannelAccountUnrecognized,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final hidden = hide ?? ref.watch(hideAmountsProvider) ?? false;
    final base = baseCurrencyCode ??
        (currencyCode == null || currencyCode!.isEmpty
            ? 'CNY'
            : ref.watch(currentLedgerProvider).valueOrNull?.currency ?? 'CNY');
    final foreign = currencyCode != null &&
        currencyCode!.isNotEmpty &&
        currencyCode!.toUpperCase() != base.toUpperCase();
    final composed = composeTransactionRowTitle(
        mode: ref.watch(noteDisplayModeProvider),
        categoryName: categoryName,
        title: title);
    final value = isTransfer
        ? (transferDirection == -1 ? -amount : amount)
        : (isExpense ? -amount : amount);
    final sign = value < 0
        ? '−'
        : (value == 0 || (isTransfer && transferDirection != 1) ? '' : '+');
    final money = '$sign'
        '${foreign || alwaysShowCurrency ? getDistinctCurrencySymbol(currencyCode?.isNotEmpty == true ? currencyCode! : base) : ''}'
        '${formatMoneyCompact(value.abs(), trimZeros: false)}';
    final hasConversion =
        foreign && nativeAmount != null && nativeAmount != amount;
    final routeText = _displayAccount(l10n);
    final hasChannel = paymentChannel != null && paymentChannel!.isNotEmpty;
    final hasAccountName = accountName?.trim().isNotEmpty ?? false;
    // v46.2 支出/收入：有渠道或账户就显示图标链（转账保持原账户文字）。
    final showRouteLogos = !isTransfer && (hasChannel || hasAccountName);
    final discount = discountAmount ?? 0;
    final discountLabel = isExpense && discount > 0
        ? l10n.transactionDiscountBadge(
            '${getDistinctCurrencySymbol(currencyCode?.isNotEmpty == true ? currencyCode! : base)}'
            '${formatMoneyCompact(discount, trimZeros: true)}')
        : null;
    final row = BeeTransactionRow(
      horizontalInset: horizontalInset,
      title: composed.primary,
      note: composed.parenNote,
      detailsNote: title.isEmpty ? null : title,
      labels: transactionRowLabels(context),
      amount: money,
      hidden: hidden,
      incomeIsRed: ref.watch(incomeExpenseColorSchemeProvider),
      converted: hasConversion
          ? '≈ ${getDistinctCurrencySymbol(base)}${formatMoneyCompact(nativeAmount!, trimZeros: false)}'
          : null,
      icon: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
              color: BeeCardTheme.of(context).soft,
              borderRadius: BorderRadius.circular(12)),
          child: Center(
              child: category == null
                  ? Icon(icon,
                      size: 19, color: Theme.of(context).colorScheme.onSurface)
                  : RecordingCategoryIcon(
                      category: category!,
                      size: 19,
                      color: Theme.of(context).colorScheme.onSurface))),
      kind: isTransfer
          ? BeeTransactionKind.transfer
          : isExpense
              ? BeeTransactionKind.expense
              : BeeTransactionKind.income,
      accountName: routeText,
      accountLogo: showRouteLogos
          ? PaymentRouteLogos(
              channel: paymentChannel,
              accountName: accountName,
              accountType: accountType,
              accountIcon: accountIcon,
              iconSize: 16,
              // 已知渠道（含 other/未知 key）走真实图标或通用占位；无渠道时
              // 只显示账户图标，不补渠道占位。
              showChannelPlaceholder: hasChannel,
              // 银行关键词全不命中：沿用原列表的 Wallet 线框图标兜底。
              accountFallbackIcon: hasAccountName
                  ? BeeLineIcon('Wallet',
                      size: 16, color: Theme.of(context).hintColor)
                  : null,
              semanticsLabel: routeText,
            )
          : null,
      accountLogoWidth: 46,
      discountLabel: discountLabel,
      categoryLabel: categoryName,
      categoryActionLabel: categoryName,
      ledgerName: ledgerName,
      happenedAt: happenedAt,
      showTime: ref.watch(showTransactionTimeProvider),
      showFullDate: showFullDate,
      selected: isSelectionMode ? isSelected : null,
      onSelected: (_) => onSelectionChanged?.call(),
      tags: (tags ?? [])
          .map(
              (t) => BeeTagData('${t.id}', t.name, _tagColor(t.color, context)))
          .toList(),
      onTagTap:
          onTagTap == null ? null : (t) => onTagTap!(int.parse(t.id), t.label),
      onMoreTagsTap: () => showBeeSheet<void>(context,
          title: l10n.tagSelectAllTags,
          child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: (tags ?? [])
                  .map((t) => BeeTag(
                      tag: BeeTagData(
                          '${t.id}', t.name, _tagColor(t.color, context)),
                      onTap: onTagTap == null
                          ? null
                          : () {
                              Navigator.pop(context);
                              onTagTap!(t.id, t.name);
                            }))
                  .toList())),
      attachmentCount: attachmentCount,
      onAttachmentTap: onAttachmentTap,
      statusLabels: [
        if (isRefunded)
          isFullyRefunded
              ? l10n.refundFullyRefunded
              : l10n.transactionDetailRefunded,
        ...linkLabels,
        if (excludeFromStats) l10n.txFlagExcludedTag,
        if (excludeFromBudget) l10n.txFlagBudgetExcludedTag
      ],
      onTap: onTap ?? () {},
      onCategoryTap: onCategoryTap ?? onTap ?? () {},
      deleteLabel: l10n.commonDelete,
      onDeleteRequested: onDelete == null || isSelectionMode
          ? null
          : () async {
              final confirmed = await AppDialog.confirm<bool>(context,
                  title: deleteConfirmTitle ?? l10n.deleteConfirmTitle,
                  message: deleteConfirmMessage ?? l10n.deleteConfirmMessage);
              if (confirmed == true) await onDelete!();
            },
    );
    return GestureDetector(
      // Consume a held press without turning its release into a selection tap.
      excludeFromSemantics: isSelectionMode,
      onLongPressStart: isSelectionMode ? (_) {} : onLongPressStart,
      child: row,
    );
  }
}
