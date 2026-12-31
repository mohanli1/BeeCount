import 'package:flutter/material.dart';
import 'package:beecount_ui/beecount_ui.dart';

/// 转账的转出 / 转入账户对。v0.5 起采用与「记一笔胶囊」一致的软底胶囊行，
/// 放在新布局顶部的类型卡片里；选择/添加/隐藏账户等业务行为由宿主注入。
class BeeTransferAccountPair extends StatelessWidget {
  const BeeTransferAccountPair(
      {super.key,
      required this.fromLabel,
      required this.toLabel,
      required this.fromName,
      required this.toName,
      this.onFrom,
      this.onTo,
      this.fromDetail,
      this.toDetail,
      this.fromIcon,
      this.toIcon});
  final String fromLabel, toLabel, fromName, toName;
  final VoidCallback? onFrom, onTo;
  final String? fromDetail, toDetail;
  final Widget? fromIcon, toIcon;

  @override
  Widget build(BuildContext context) {
    final cards = BeeCardTheme.of(context);
    Widget row({
      required String name,
      required String label,
      String? detail,
      Widget? icon,
      VoidCallback? onTap,
    }) =>
        Material(
          color: cards.soft,
          borderRadius: BorderRadius.circular(18),
          child: BeeMenuRow(
            title: name,
            subtitle: [label, if (detail != null) detail].join(' · '),
            leading: icon ?? const BeeLineIcon('Wallet', size: 21),
            onTap: onTap,
          ),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      child: Column(children: [
        row(
            name: fromName,
            label: fromLabel,
            detail: fromDetail,
            icon: fromIcon,
            onTap: onFrom),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            const SizedBox(width: 22),
            const BeeLineIcon('ArrowDown', size: 16),
            const SizedBox(width: 10),
            Expanded(
                child: Divider(
                    color: Theme.of(context).dividerColor, height: 1)),
          ]),
        ),
        row(
            name: toName,
            label: toLabel,
            detail: toDetail,
            icon: toIcon,
            onTap: onTo),
      ]),
    );
  }
}
