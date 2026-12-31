import 'package:beecount_business_ui/beecount_business_ui.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';

import '../../../data/db.dart';
import '../../../l10n/app_localizations.dart';
import '../../../utils/account_type_utils.dart';
import '../../../utils/reimbursement_amounts.dart';

/// 统一的「报销到账 / 报销收款 / 结清差额」目标账户选择弹层。
///
/// 走全 App 一致的账户选择器（图标 + 类型副标题 + 搜索），并且只列出真实
/// 资金账户：[isReimbursementTargetAccount] 已排除借贷往来虚拟账户
/// （借出 / 借入）与隐藏账户，避免出现「报销到借出账户」。
///
/// 返回选中的账户 id；取消返回 null。
Future<int?> pickReimbursementAccount(
  BuildContext context, {
  required List<Account> accounts,
  int? selectedId,
  String title = '报销到账账户',
}) async {
  final l = AppLocalizations.of(context);
  final usable = reimbursementTargetAccounts(accounts);
  if (usable.isEmpty) {
    showBeeToast(
      context,
      '没有可用的到账账户，请先创建普通资金账户（借出/借入往来账户与隐藏账户不可选）',
      tone: BeeTone.warning,
    );
    return null;
  }
  final picked = await showBeeSheet<String>(
    context,
    title: title,
    child: BeeAccountPicker(
      currency: usable.first.currency,
      filterByCurrency: false,
      allowUnset: false,
      unsetLabel: title,
      accounts: [
        for (final a in usable)
          BeeAccountChoice(
            id: '${a.id}',
            name: a.name,
            currency: a.currency,
            detail: getAccountTypeLabel(context, a.type),
            icon: AccountTypeIcon(type: a.type, icon: a.icon, size: 24),
          ),
      ],
      selected: selectedId?.toString(),
      searchLabel: l.commonSearch,
      emptyLabel: l.widgetNoAccounts,
      onSelected: (id) => Navigator.of(context).pop(id),
    ),
  );
  return picked == null ? null : int.tryParse(picked);
}
