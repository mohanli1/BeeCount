import 'package:flutter/material.dart';
import 'package:beecount_ui/beecount_ui.dart';
import '../../../shared/appearance/bindings/page_skin_composition.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../providers/budget_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:beecount_business_ui/beecount_business_ui.dart';
import '../../../../providers.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../shared/branding/bee_artwork.dart';
import '../../../../utils/format_money.dart';
import 'home_budget_summary.dart';
import 'home_budget_indicator.dart';
import '../../../transaction/reimbursement/reimbursement_page.dart';
import '../../../transaction/loan/loan_center_page.dart';
import '../../../../utils/format_utils.dart';
import '../../../../utils/currencies.dart';

final homeBrandVisibleProvider = StateProvider<bool>((ref) => true);
final homeBrandPreferenceInitProvider = FutureProvider<void>((ref) async {
  final prefs = await SharedPreferences.getInstance();
  ref.read(homeBrandVisibleProvider.notifier).state =
      prefs.getBool('v4_home_show_brand') ?? true;
});
Future<void> setHomeBrandVisible(WidgetRef ref, bool value) async {
  await ref.read(homeBrandPreferenceInitProvider.future);
  if (!ref.context.mounted) return;
  ref.read(homeBrandVisibleProvider.notifier).state = value;
  final prefs = await SharedPreferences.getInstance();
  await prefs.setBool('v4_home_show_brand', value);
}

/// Real monthly totals and cached reload values remain in the App adapter.
class HomeOverview extends ConsumerWidget {
  const HomeOverview(
      {super.key,
      required this.onLedgerTap,
      required this.onMonthTap,
      required this.actions,
      this.jumping = false});
  final VoidCallback onLedgerTap, onMonthTap;
  final List<Widget> actions;
  final bool jumping;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    ref.watch(homeBrandPreferenceInitProvider);
    ref.watch(homeSummaryPreferenceInitProvider);
    final style = ref.watch(homeSummaryStyleProvider);
    final fullSummary = style == BeeHomeSummaryStyle.full;
    final id = ref.watch(currentLedgerIdProvider);
    final ledger = ref.watch(currentLedgerProvider).valueOrNull;
    final month = ref.watch(selectedMonthProvider);
    final params = (ledgerId: id, month: month);
    ref.watch(monthlyTotalsProvider(params));
    final (income, expense) =
        ref.watch(lastMonthlyTotalsProvider(params)) ?? (0.0, 0.0);
    // v40：首页常驻快捷入口的数据（报销待处理汇总 / 借贷待收待还汇总）。
    final reimburseSummary =
        ref.watch(reimbursementPendingSummaryProvider(id)).valueOrNull;
    final loanSummary = ref.watch(loanSummaryProvider(id));
    final hidden = ref.watch(hideAmountsProvider);
    final currency = ledger?.currency ?? 'CNY';
    final compact = ref.watch(compactAmountProvider);
    String amount(double value) => compact
        ? formatDisplayAmount(value,
            currencyCode: currency,
            useCompactFormat: true,
            isChineseLocale:
                Localizations.localeOf(context).languageCode == 'zh',
            signed: false)
        : formatMoneyCompact(value, trimZeros: false);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      V4HomeSkinHeader(
          child: SizedBox(
              height: 64,
              child: BeeHomeIdentity(
                  name: l10n.homeAppTitle,
                  pageTitle: l10n.tabHome,
                  ledger: ledger == null
                      ? l10n.ledgersNew
                      : translateLedgerName(context, ledger.name),
                  logo: BeeIcon(
                      size: 28, color: Theme.of(context).colorScheme.primary),
                  onLedgerTap: onLedgerTap,
                  actions: actions,
                  showBrand: ref.watch(homeBrandVisibleProvider)))),
      const SizedBox(height: 5),
      BeeSummaryCard(
        style: style,
        budgetIndicator:
            !fullSummary && ref.watch(homeBudgetCardEnabledProvider)
                ? HomeBudgetIndicator(
                    diameter: MediaQuery.sizeOf(context).width < 350 ? 72 : 86)
                : null,
        title:
            '${l10n.homeYear(month.year)} ${l10n.homeMonth('${month.month}')}${jumping ? ' …' : ''}',
        amountLabel: l10n.v4HomeMonthExpense,
        amount: amount(expense),
        prefix: getCurrencySymbol(currency),
        currencyLabel: fullSummary
            ? '${getCurrencyName(currency, context)} · $currency'
            : currency,
        expenseLabel: l10n.v4HomeMonthBalance,
        expense: amount(income - expense),
        incomeLabel: l10n.v4HomeMonthIncome,
        income: amount(income),
        hidden: hidden,
        onContextTap: jumping ? null : onMonthTap,
        privacyLabel: hidden ? l10n.v4AmountsShow : l10n.v4AmountsHide,
        onPrivacyTap: () =>
            ref.read(hideAmountsProvider.notifier).state = !hidden,
        budget: fullSummary &&
                ref.watch(homeBudgetCardEnabledProvider) &&
                ref.watch(budgetOverviewProvider).valueOrNull?.totalBudget !=
                    null
            ? const HomeBudgetSummary()
            : null,
      ),
      // v40：报销 / 借入借出 改为始终可见的首页快捷入口，不再依赖
      // 「有待报销」才漏出一行 11px 小字。
      Padding(
        padding: const EdgeInsets.only(top: 8, left: 2, right: 2),
        child: Row(children: [
          Expanded(
            child: _HomeQuickEntry(
              key: const ValueKey('home-reimbursement-entry'),
              icon: 'ReceiptText',
              title: l10n.reimbursement,
              subtitle: reimburseSummary != null && reimburseSummary.count > 0
                  ? '${l10n.reimbursementPending} ${hidden ? '****' : '${getCurrencySymbol(currency)}${amount(reimburseSummary.amount)}'}'
                  : l10n.reimbursementManage,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const ReimbursementPage(),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _HomeQuickEntry(
              key: const ValueKey('home-loans-entry'),
              iconWidget: const Icon(Icons.handshake_outlined, size: 18),
              title: l10n.loanCenterTitle,
              subtitle: loanSummary.openCount == 0
                  ? l10n.loanNew
                  : loanSummary.toCollect > 0
                      ? '${l10n.loanPendingCollection} ${hidden ? '****' : '${getCurrencySymbol(currency)}${amount(loanSummary.toCollect)}'}'
                      : '${l10n.loanPendingRepayment} ${hidden ? '****' : '${getCurrencySymbol(currency)}${amount(loanSummary.toRepay)}'}',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const LoanCenterPage(),
                ),
              ),
            ),
          ),
        ]),
      ),
    ]);
  }
}

class _HomeQuickEntry extends StatelessWidget {
  const _HomeQuickEntry({
    super.key,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.icon,
    this.iconWidget,
  });

  final String title, subtitle;
  final VoidCallback onTap;
  final String? icon;
  final Widget? iconWidget;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final hint = theme.hintColor;
    return BeeSurface(
      borderRadius: BorderRadius.circular(14),
      padding: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(9, 8, 5, 8),
          child: Row(children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: primary.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(9),
              ),
              child: iconWidget ??
                  BeeLineIcon(icon ?? 'ReceiptText', size: 17, color: primary),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 1),
                  Text(subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10, color: hint)),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 15, color: hint),
          ]),
        ),
      ),
    );
  }
}
