import '../data/payment_channels.dart';
import '../l10n/app_localizations.dart';

/// 支付渠道稳定 key → 当前语言的完整名称（微信支付/支付宝/云闪付/美团支付/京东支付）。
/// 未知 key 原样返回，保证不丢信息。
String? paymentChannelLabel(AppLocalizations l10n, String? key) {
  if (key == null || key.isEmpty) return null;
  switch (key) {
    case PaymentChannels.wechat:
      return l10n.paymentChannelWechat;
    case PaymentChannels.alipay:
      return l10n.paymentChannelAlipay;
    case PaymentChannels.unionpay:
      return l10n.paymentChannelUnionpay;
    case PaymentChannels.meituan:
      return l10n.paymentChannelMeituan;
    case PaymentChannels.jd:
      return l10n.paymentChannelJd;
    case PaymentChannels.other:
      return l10n.paymentChannelOther;
    default:
      return key;
  }
}

/// 渠道短名（列表徽标用：[微信] / [支付宝] / [云闪付] / [美团] / [京东]）。
String? paymentChannelShortLabel(AppLocalizations l10n, String? key) {
  if (key == null || key.isEmpty) return null;
  switch (key) {
    case PaymentChannels.wechat:
      return l10n.paymentChannelShortWechat;
    case PaymentChannels.alipay:
      return l10n.paymentChannelShortAlipay;
    case PaymentChannels.unionpay:
      return l10n.paymentChannelShortUnionpay;
    case PaymentChannels.meituan:
      return l10n.paymentChannelShortMeituan;
    case PaymentChannels.jd:
      return l10n.paymentChannelShortJd;
    case PaymentChannels.other:
      return l10n.paymentChannelShortOther;
    default:
      return key;
  }
}

/// 链路文案：`微信支付 → 招商银行信用卡(1234)`；只有渠道时只显示渠道（传了
/// [accountFallback] 则显示 `微信支付 → 账户未识别`）；账户名等于渠道全名
/// （如 AI 把"微信支付"既当账户又当渠道）时不重复拼接。
String paymentChannelRouteText(
  AppLocalizations l10n, {
  String? channel,
  String? accountName,
  String? accountFallback,
}) {
  final label = paymentChannelLabel(l10n, channel);
  final account = accountName?.trim();
  if (label == null) return account ?? '';
  if (account == null || account.isEmpty) {
    return accountFallback == null ? label : '$label → $accountFallback';
  }
  if (account == label) return label;
  return '$label → $account';
}
