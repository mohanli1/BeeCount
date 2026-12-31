import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';

/// 报销链路时间文案：今天 / 昨天 / M月d日 / yyyy年M月d日。
String reimbursementChainTime(DateTime when, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(when.year, when.month, when.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return '今天';
  if (diff == 1) return '昨天';
  if (when.year == n.year) return '${when.month}月${when.day}日';
  return '${when.year}年${when.month}月${when.day}日';
}

/// 报销链路行（参考薄荷「原交易」链路样式）：
/// `金额 · 类型 · 链路 · 时间`，整行可点，用于从记账页跳到关联的
/// 已报销流水 / 原账单流水。
class ReimbursementChainRow extends StatelessWidget {
  const ReimbursementChainRow({
    super.key,
    required this.segments,
    required this.onTap,
    this.icon = 'ReceiptText',
  });

  /// 依次渲染的文本段：金额、类型、链路、时间，以圆点分隔。
  final List<String> segments;
  final VoidCallback? onTap;
  final String icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hint = theme.hintColor;
    final onSurface = theme.colorScheme.onSurface;
    final soft = BeeCardTheme.of(context).soft;
    final spans = <InlineSpan>[];
    for (var i = 0; i < segments.length; i++) {
      final text = segments[i];
      if (text.isEmpty) continue;
      if (spans.isNotEmpty) {
        spans.add(TextSpan(
            text: ' · ',
            style: TextStyle(fontSize: 12, color: hint.withValues(alpha: .7))));
      }
      spans.add(TextSpan(
        text: text,
        style: TextStyle(
          fontSize: 12,
          height: 1.2,
          fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w400,
          color: i == 0 ? onSurface : hint,
        ),
      ));
    }
    return Material(
      color: soft,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 36,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(children: [
              BeeLineIcon(icon, size: 15, color: hint),
              const SizedBox(width: 6),
              Expanded(
                child: Text.rich(TextSpan(children: spans),
                    maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              if (onTap != null) ...[
                const SizedBox(width: 4),
                Icon(Icons.chevron_right_rounded, size: 18, color: hint),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}
