import 'package:beecount_business_ui/beecount_business_ui.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';

/// v0.6 预算列表卡片：名称 - 期间 ｜ 期数徽标 ｜ 剩余，进度条 + 百分比文案。
/// 纯展示；数据/口径全部由页面与仓库提供（与旧预算口径一致）。
class BudgetListCard extends StatelessWidget {
  const BudgetListCard({
    super.key,
    required this.name,
    required this.periodLabel,
    required this.periodIndex,
    required this.periodTotal,
    required this.percentText,
    required this.remainingText,
    required this.progress,
    required this.tone,
    this.negativeRemaining = false,
    this.onTap,
    this.onPeriodTap,
    this.periodBadgeKey,
  });

  final String name;
  final String periodLabel;
  final int periodIndex;
  final int periodTotal;
  final String percentText;
  final String remainingText;
  final double progress;
  final BeeBudgetTone tone;
  final bool negativeRemaining;
  final VoidCallback? onTap;
  final VoidCallback? onPeriodTap;
  final Key? periodBadgeKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cards = BeeCardTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: cards.surface,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(15, 13, 15, 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Expanded(
                    child: Text('$name - $periodLabel',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(width: 6),
                  Material(
                    color: cards.soft,
                    borderRadius: BorderRadius.circular(9),
                    child: InkWell(
                      key: periodBadgeKey,
                      borderRadius: BorderRadius.circular(9),
                      onTap: onPeriodTap,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        child: Text('$periodIndex/$periodTotal',
                            style: TextStyle(
                                fontSize: 10.5,
                                height: 1.2,
                                fontWeight: FontWeight.w600,
                                color: theme.hintColor)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 118),
                    child: Text(remainingText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: negativeRemaining
                                ? theme.colorScheme.error
                                : theme.hintColor)),
                  ),
                ]),
                const SizedBox(height: 12),
                BeeBudgetProgress(
                    progress: progress,
                    tone: tone,
                    label: percentText,
                    height: 8,
                    accentForNormal: true),
                const SizedBox(height: 7),
                Text(percentText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: theme.hintColor)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
