import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';

import '../utils/account_type_utils.dart';
import '../utils/payment_channel_icons.dart';

/// 支付链路图标：`[渠道图标] · [账户图标]`。
///
/// 账单列表项（只读）与记账页第二行胶囊（可点）共用，保证图标大小、间距、
/// 兜底表现一致：
/// - 渠道：稳定 key → 主题支付图标；为空/`other`/未知 → 通用占位（或隐藏）。
/// - 账户：优先账户显式图标（`accounts.icon` 为有效 `brand:` / `md:` / `svg:`），
///   其次账户名关键词匹配主题银行/钱包图标；匹配不到用 [accountFallbackIcon]
///   （记账页的原账户类型图标）或通用占位。
/// - 两个槽位都有内容时才显示中间圆点；圆点不响应点击。
/// - 渠道与账户图标相同（微信→微信零钱等）或显式品牌与渠道同品牌时只显示一个
///   图标：只读模式单图标，可点模式保留左右两个触区（分别点开渠道/账户），共享
///   中间图标；合并时优先显示账户显式图标。
/// - [onChannelTap] / [onAccountTap] 非空时各槽位包 InkWell，点击区默认 40×40dp。
class PaymentRouteLogos extends StatelessWidget {
  const PaymentRouteLogos({
    super.key,
    this.channel,
    this.accountName,
    this.accountType,
    this.accountIcon,
    this.iconSize = 16,
    this.showChannelPlaceholder = false,
    this.showAccountPlaceholder = false,
    this.channelPlaceholderIcon = 'CreditCard',
    this.accountPlaceholderIcon = 'Wallet',
    this.accountFallbackIcon,
    this.onChannelTap,
    this.onAccountTap,
    this.tapTargetWidth = 40,
    this.tapTargetHeight = 40,
    this.semanticsLabel,
    this.channelTooltip,
    this.accountTooltip,
    this.channelLogoKey = const ValueKey('payment-route-channel-logo'),
    this.accountLogoKey = const ValueKey('payment-route-account-logo'),
    this.dotKey = const ValueKey('payment-route-dot'),
    this.channelTapKey,
    this.accountTapKey,
  });

  /// 支付渠道稳定 key（`wechat`/`alipay`/`unionpay`/`meituan`/`jd`…）。
  final String? channel;

  /// 账户名（用于关键词匹配银行/钱包图标）。
  final String? accountName;

  /// 账户类型与显式图标（`accounts.type` / `accounts.icon`）；显式图标有效时
  /// 优先于 [accountName] 关键词映射。两者均可选，不传时行为不变。
  final String? accountType;
  final String? accountIcon;
  final double iconSize;

  /// 渠道/账户为空时是否仍显示通用占位图标（记账页用来保证两个选择器可点）。
  final bool showChannelPlaceholder, showAccountPlaceholder;
  final String channelPlaceholderIcon, accountPlaceholderIcon;

  /// 账户名匹配不到主题图标时的兜底（如账户自身的类型图标）。
  final Widget? accountFallbackIcon;
  final VoidCallback? onChannelTap, onAccountTap;
  final double tapTargetWidth, tapTargetHeight;

  /// 只读链的完整无障碍文案（如「支付宝 → 招商银行信用卡」）。
  final String? semanticsLabel;
  final String? channelTooltip, accountTooltip;
  final Key channelLogoKey, accountLogoKey, dotKey;

  /// 可点模式的触区 key（记账页用来定位渠道/账户两个选择器入口）。
  final Key? channelTapKey, accountTapKey;

  @override
  Widget build(BuildContext context) {
    final channelAsset = PaymentChannelIcons.channelAsset(channel);
    final iconSpec = resolveAccountIcon(accountIcon);
    final explicitAccount = iconSpec.isExplicit;
    final accountAsset = explicitAccount
        ? null
        : PaymentChannelIcons.accountAsset(accountName);
    final showChannel =
        channelAsset != null || showChannelPlaceholder || onChannelTap != null;
    final showAccount = explicitAccount ||
        accountAsset != null ||
        accountFallbackIcon != null ||
        showAccountPlaceholder ||
        onAccountTap != null;
    if (!showChannel && !showAccount) return const SizedBox.shrink();

    // v49.1：渠道与账户图标相同（微信支付 → 微信零钱、支付宝 → 余额宝…）时
    // 不重复画两个相同 logo：只读列表合并成一个图标；可点模式保留左右两个
    // 触区（分别打开渠道/账户弹层），共享中间一个图标。
    // 账户显式品牌图标与渠道同品牌（`brand:alipay` ↔ `alipay`）同样合并。
    final sameLogo = showChannel &&
        showAccount &&
        channelAsset != null &&
        (channelAsset == accountAsset ||
            PaymentChannelIcons.isSameChannelBrand(
                channel, iconSpec.brandKey));

    Widget row;
    if (sameLogo) {
      // 显式图标优先：合并时优先显示账户自身图标。
      final logo = explicitAccount
          ? _explicitLogo(
              key: channelLogoKey,
              spec: iconSpec,
            )
          : _logo(
              context,
              key: channelLogoKey,
              asset: channelAsset,
              placeholderIcon: channelPlaceholderIcon,
            );
      if (onChannelTap == null && onAccountTap == null) {
        row = logo;
      } else if (onChannelTap != null && onAccountTap != null) {
        row = SizedBox(
          width: tapTargetWidth * 2,
          height: tapTargetHeight,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                _mergedTap(
                  key: channelTapKey,
                  onTap: onChannelTap!,
                  tooltip: channelTooltip,
                ),
                _mergedTap(
                  key: accountTapKey,
                  onTap: onAccountTap!,
                  tooltip: accountTooltip,
                ),
              ]),
              IgnorePointer(child: logo),
            ],
          ),
        );
      } else {
        final channelSide = onChannelTap != null;
        row = _tappable(
          logo,
          onChannelTap ?? onAccountTap!,
          channelSide ? channelTooltip : accountTooltip,
          channelSide ? channelTapKey : accountTapKey,
        );
      }
    } else {
      Widget channelLogo = _logo(
        context,
        key: channelLogoKey,
        asset: channelAsset,
        placeholderIcon: channelPlaceholderIcon,
      );
      Widget accountLogo = explicitAccount
          ? _explicitLogo(
              key: accountLogoKey,
              spec: iconSpec,
            )
          : _logo(
              context,
              key: accountLogoKey,
              asset: accountAsset,
              placeholderIcon: accountPlaceholderIcon,
              fallback: accountFallbackIcon,
            );
      if (onChannelTap != null) {
        channelLogo = _tappable(
            channelLogo, onChannelTap!, channelTooltip, channelTapKey);
      }
      if (onAccountTap != null) {
        accountLogo = _tappable(
            accountLogo, onAccountTap!, accountTooltip, accountTapKey);
      }

      // v49.1：只渲染实际展示的槽位——没有账户时不渲染账户占位（列表项
      // 无账户时此前会多出钱包占位图标），没有渠道时不渲染渠道占位。
      row = Row(mainAxisSize: MainAxisSize.min, children: [
        if (showChannel) channelLogo,
        if (showChannel && showAccount)
          SizedBox(
            width: 10,
            height: iconSize,
            child: Center(
              child: Container(
                key: dotKey,
                width: 3,
                height: 3,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Theme.of(context).hintColor.withValues(alpha: .55),
                ),
              ),
            ),
          ),
        if (showAccount) accountLogo,
      ]);
    }
    final label = semanticsLabel;
    if (label != null && label.isNotEmpty) {
      row = Semantics(
        container: true,
        label: label,
        child: ExcludeSemantics(child: row),
      );
    }
    return row;
  }

  /// 合并图标模式下左右半区的触区（不画内容，只负责点击/Tooltip）。
  Widget _mergedTap({
    required Key? key,
    required VoidCallback onTap,
    required String? tooltip,
  }) {
    Widget target = InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(iconSize * .36),
      child: SizedBox(width: tapTargetWidth, height: tapTargetHeight),
    );
    if (tooltip != null && tooltip.isNotEmpty) {
      target = Tooltip(message: tooltip, child: target);
    }
    return target;
  }

  Widget _tappable(
      Widget child, VoidCallback onTap, String? tooltip, Key? key) {
    Widget target = InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(iconSize * .36),
      child: SizedBox(
        width: tapTargetWidth,
        height: tapTargetHeight,
        child: Center(child: child),
      ),
    );
    if (tooltip != null && tooltip.isNotEmpty) {
      target = Tooltip(message: tooltip, child: target);
    }
    return target;
  }

  /// 账户显式自定义图标（有效 `brand:` / `md:` / `svg:`）；外层 SizedBox 固定
  /// 尺寸并保留语义 key（独立显示用 accountLogoKey，合并时用 channelLogoKey）。
  Widget _explicitLogo({
    required Key key,
    required AccountIconSpec spec,
  }) {
    return SizedBox(
      key: key,
      width: iconSize,
      height: iconSize,
      child: AccountTypeIcon(
        type: accountType ?? '',
        icon: spec.canonicalIcon,
        size: iconSize,
      ),
    );
  }

  Widget _logo(
    BuildContext context, {
    required Key key,
    required String? asset,
    required String placeholderIcon,
    Widget? fallback,
  }) {
    if (asset != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(iconSize * .28),
        child: Image.asset(
          asset,
          key: key,
          width: iconSize,
          height: iconSize,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          errorBuilder: (context, _, __) =>
              _placeholder(context, key, placeholderIcon),
        ),
      );
    }
    if (fallback != null) {
      return SizedBox(
        key: key,
        width: iconSize,
        height: iconSize,
        child: FittedBox(fit: BoxFit.contain, child: fallback),
      );
    }
    return _placeholder(context, key, placeholderIcon);
  }

  Widget _placeholder(BuildContext context, Key key, String icon) {
    final scheme = Theme.of(context).colorScheme;
    final colors = BeeCardTheme.of(context);
    return Container(
      key: key,
      width: iconSize,
      height: iconSize,
      decoration: BoxDecoration(
        color: colors.soft,
        borderRadius: BorderRadius.circular(iconSize * .28),
      ),
      child: Center(
        child: BeeLineIcon(
          icon,
          size: iconSize * .62,
          color: scheme.onSurface.withValues(alpha: .5),
        ),
      ),
    );
  }
}
