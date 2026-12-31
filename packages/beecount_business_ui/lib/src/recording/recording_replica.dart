import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 「记一笔胶囊」：两行横向可滑动的字段胶囊之一。
///
/// 视觉对齐记账参考稿：浅色底、圆角胶囊、左侧小图标 + 当前值/占位文案。
/// 选中态（如不计收支、报销）用主色浅底 + 主色文字/图标。
class RecordingCapsule extends StatelessWidget {
  const RecordingCapsule({
    super.key,
    this.icon,
    this.leading,
    this.label,
    this.child,
    this.onTap,
    this.active = false,
    this.tooltip,
    this.height = 36,
    this.maxWidth,
  }) : assert(label != null || child != null);

  final String? icon;
  final Widget? leading;
  final String? label;
  final Widget? child;
  final VoidCallback? onTap;
  final bool active;
  final String? tooltip;
  final double height;
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = BeeCardTheme.of(context);
    final fg = active ? scheme.primary : scheme.onSurface.withValues(alpha: .72);
    final bg = active
        ? Color.alphaBlend(scheme.primary.withValues(alpha: .14), colors.surface)
        : colors.soft;
    Widget body = Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(height / 2),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (leading != null) ...[
          leading!,
          const SizedBox(width: 4),
        ] else if (icon != null) ...[
          BeeLineIcon(icon!, size: 15, color: fg),
          const SizedBox(width: 4),
        ],
        if (child != null)
          maxWidth == null
              ? child!
              : Flexible(child: child!)
        else
          maxWidth == null
              ? Text(
                  label!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.1,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    color: fg,
                  ),
                )
              : Flexible(
                  child: Text(
                    label!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.1,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: fg,
                    ),
                  ),
                ),
      ]),
    );
    if (maxWidth != null) {
      body = ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth!), child: body);
    }
    final tappable = onTap == null
        ? body
        : Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(height / 2),
              child: body,
            ));
    if (tooltip == null || tooltip!.isEmpty) return tappable;
    return Tooltip(message: tooltip!, child: tappable);
  }
}

/// 一行横向可滑动的「记一笔胶囊」。
class RecordingCapsuleRow extends StatelessWidget {
  const RecordingCapsuleRow({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const ClampingScrollPhysics(),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              children[i],
            ]
          ],
        ),
      );
}

/// 参考稿的「备注 + 金额」卡片：左侧备注，右侧金额。
///
/// 备注输入、历史备注、金额四则运算和折算均由宿主注入；本组件只负责排版。
class RecordingNoteAmountCard extends StatelessWidget {
  const RecordingNoteAmountCard({
    super.key,
    required this.note,
    required this.amount,
    required this.symbol,
    this.hint,
    this.equals,
    this.conversion,
    this.discount,
    this.compact = false,
  });

  final Widget note;
  final String amount;
  final String symbol;
  final Widget? hint;
  final Widget? equals;
  final Widget? conversion;

  /// 金额卡片右下角的优惠胶囊（如「优惠」/「已优惠 ¥1」）；与 hint 同行，
  /// 有 [conversion]/[equals] 时仍显示在最右。
  final Widget? discount;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hintColor = Theme.of(context).hintColor;
    return BeeSurface(
      key: const ValueKey('recording-note-amount'),
      borderRadius: BorderRadius.circular(18),
      padding: EdgeInsets.fromLTRB(12, compact ? 5 : 6, 12, compact ? 5 : 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: note),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: BoxConstraints(
                    maxWidth:
                        MediaQuery.sizeOf(context).width <= 340 ? 122 : 170),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        symbol,
                        style: TextStyle(
                          fontSize: compact ? 15 : 17,
                          fontWeight: FontWeight.w500,
                          color: scheme.onSurface.withValues(alpha: .72),
                        ),
                      ),
                      const SizedBox(width: 3),
                      Text(
                        amount,
                        key: const ValueKey('recording-amount'),
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: compact ? 27 : 31,
                          fontWeight: FontWeight.w600,
                          height: 1.05,
                          letterSpacing: 0,
                          color: scheme.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          // 优惠胶囊不额外开行且只挂一处：有等于号时挂等于号行（最下排），
          // 否则挂折算行，再否则与「支持 + - × ÷ 四则运算」提示同排。
          if (conversion != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: equals != null || discount == null
                  ? conversion!
                  : Row(children: [
                      Expanded(child: conversion!),
                      const SizedBox(width: 6),
                      discount!,
                    ]),
            ),
          if (equals != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: discount == null
                  ? Align(alignment: Alignment.centerRight, child: equals!)
                  : Row(children: [
                      Expanded(
                        child: Align(
                            alignment: Alignment.centerRight, child: equals!),
                      ),
                      const SizedBox(width: 6),
                      discount!,
                    ]),
            ),
          if (conversion == null &&
              equals == null &&
              (discount != null || hint != null))
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Row(children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: hint != null
                        ? DefaultTextStyle.merge(
                            style: TextStyle(
                                fontSize: 11, height: 1.2, color: hintColor),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            child: hint!,
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
                if (discount != null) ...[
                  const SizedBox(width: 6),
                  discount!,
                ],
              ]),
            ),
        ],
      ),
    );
  }
}

/// 左侧参考稿的记账键盘：
/// ```
/// 1  2  3  ⌫
/// 4  5  6  + / −
/// 7  8  9  × / ÷
/// .  0  再记  保存
/// ```
/// 运算符占一列（左右各一个可点区域，中间斜杠分隔），底部直接承载
/// 「再记 / 保存」，不再额外占一行。等于号由宿主在金额下方展示（仅
/// 运算态出现），保存也会自动结算未完成的运算。
class RecordingReplicaKeypad extends StatelessWidget {
  const RecordingReplicaKeypad({
    super.key,
    required this.onDigit,
    required this.onOperator,
    required this.onBackspace,
    required this.onClear,
    required this.deleteLabel,
    required this.saveLabel,
    required this.onSave,
    this.saveNextLabel,
    this.onSaveNext,
    this.showSaveNext = false,
    this.saving = false,
    this.compact = false,
    this.rowHeight,
  });
  final ValueChanged<String> onDigit;
  final ValueChanged<String> onOperator;
  final VoidCallback onBackspace;
  final VoidCallback onClear;
  final String deleteLabel;
  final String saveLabel;
  final VoidCallback? onSave;
  final String? saveNextLabel;
  final VoidCallback? onSaveNext;
  final bool showSaveNext;
  final bool saving;
  final bool compact;
  final double? rowHeight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = BeeCardTheme.of(context);
    final h = rowHeight ?? (compact ? 44.0 : 46.0);
    final gap = compact ? 4.0 : 5.0;
    final scheme = theme.colorScheme;

    Widget digit(String value) => Expanded(
          child: _ReplicaKey(
            key: ValueKey('recording-key-$value'),
            height: h,
            onTap: () {
              HapticFeedback.selectionClick();
              onDigit(value);
            },
            child: Text(
              value,
              style: TextStyle(
                fontSize: compact ? 22 : 24,
                fontWeight: FontWeight.w500,
                color: scheme.onSurface,
              ),
            ),
          ),
        );

    Widget operatorCluster(String first, String second) {
      TextStyle style(String value) => TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w500,
            color: Color.lerp(scheme.primary, scheme.onSurface, .35),
          );
      return Expanded(
        child: SizedBox(
          height: h,
          child: Material(
            color: colors.surface,
            elevation: .3,
            shadowColor: Colors.black.withValues(alpha: .08),
            borderRadius: BorderRadius.circular(12),
            child: Row(children: [
              Expanded(
                child: InkWell(
                  key: ValueKey('recording-key-$first'),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    onOperator(first);
                  },
                  borderRadius: const BorderRadius.horizontal(
                      left: Radius.circular(12)),
                  child: Center(
                      child: Text(first == '-' ? '−' : first,
                          style: style(first))),
                ),
              ),
              Text('/',
                  style: TextStyle(
                      fontSize: 15, color: theme.hintColor.withValues(alpha: .8))),
              Expanded(
                child: InkWell(
                  key: ValueKey('recording-key-$second'),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    onOperator(second);
                  },
                  borderRadius: const BorderRadius.horizontal(
                      right: Radius.circular(12)),
                  child: Center(
                      child: Text(second == '-' ? '−' : second,
                          style: style(second))),
                ),
              ),
            ]),
          ),
        ),
      );
    }

    final backspace = Expanded(
      child: _ReplicaKey(
        key: const ValueKey('recording-key-⌫'),
        height: h,
        onTap: onBackspace,
        onLongPress: onClear,
        semanticLabel: deleteLabel,
        child: BeeLineIcon('Delete', size: 20, color: scheme.onSurface),
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(children: [
          digit('1'),
          SizedBox(width: gap),
          digit('2'),
          SizedBox(width: gap),
          digit('3'),
          SizedBox(width: gap),
          backspace,
        ]),
        SizedBox(height: gap),
        Row(children: [
          digit('4'),
          SizedBox(width: gap),
          digit('5'),
          SizedBox(width: gap),
          digit('6'),
          SizedBox(width: gap),
          operatorCluster('+', '-'),
        ]),
        SizedBox(height: gap),
        Row(children: [
          digit('7'),
          SizedBox(width: gap),
          digit('8'),
          SizedBox(width: gap),
          digit('9'),
          SizedBox(width: gap),
          operatorCluster('×', '÷'),
        ]),
        SizedBox(height: gap),
        Row(children: [
          digit('.'),
          SizedBox(width: gap),
          digit('0'),
          SizedBox(width: gap),
          Expanded(
            flex: 3,
            child: RecordingReplicaActions(
              height: h,
              saveLabel: saveLabel,
              onSave: onSave,
              saveNextLabel: saveNextLabel,
              onSaveNext: onSaveNext,
              showSaveNext: showSaveNext,
              saving: saving,
              saveNextFlex: 1,
              saveFlex: showSaveNext ? 2 : 3,
            ),
          ),
        ]),
      ],
    );
  }
}

/// 「再记 / 保存」按钮组。新键盘把它放在最后一行；软键盘弹出（数字键盘
/// 收起）时宿主也复用同一组按钮，保证保存始终可达。
class RecordingReplicaActions extends StatelessWidget {
  const RecordingReplicaActions({
    super.key,
    required this.saveLabel,
    required this.onSave,
    this.saveNextLabel,
    this.onSaveNext,
    this.showSaveNext = false,
    this.saving = false,
    this.height = 46,
    this.saveNextFlex = 100,
    this.saveFlex = 160,
  });
  final String saveLabel;
  final VoidCallback? onSave;
  final String? saveNextLabel;
  final VoidCallback? onSaveNext;
  final bool showSaveNext;
  final bool saving;
  final double height;
  final int saveNextFlex, saveFlex;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = BeeCardTheme.of(context);
    final scheme = theme.colorScheme;
    Widget action({
      required Key key,
      required Widget child,
      required VoidCallback? onPressed,
      required bool primary,
      required int flex,
    }) =>
        Expanded(
          flex: flex,
          child: SizedBox(
            height: height,
            child: FilledButton(
              key: key,
              onPressed: onPressed,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                minimumSize: Size(0, height),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                elevation: 0,
                backgroundColor: primary ? scheme.primary : colors.surface,
                foregroundColor:
                    primary ? scheme.onPrimary : scheme.onSurface,
                disabledBackgroundColor: primary
                    ? scheme.primary.withValues(alpha: .45)
                    : colors.surface,
                disabledForegroundColor: theme.hintColor,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              child: child,
            ),
          ),
        );

    return Row(children: [
      if (showSaveNext) ...[
        action(
          key: const ValueKey('recording-save-next'),
          flex: saveNextFlex,
          primary: false,
          onPressed: onSaveNext,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(saveNextLabel ?? '',
                maxLines: 1,
                style:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
          ),
        ),
        const SizedBox(width: 5),
      ],
      action(
        key: const ValueKey('recording-save'),
        flex: saveFlex,
        primary: true,
        onPressed: onSave,
        child: saving
            ? SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor:
                        AlwaysStoppedAnimation<Color>(scheme.onPrimary)))
            : FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(saveLabel,
                    maxLines: 1,
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600)),
              ),
      ),
    ]);
  }
}

class _ReplicaKey extends StatelessWidget {
  const _ReplicaKey({
    super.key,
    required this.height,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.semanticLabel,
  });
  final double height;
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final colors = BeeCardTheme.of(context);
    Widget key = SizedBox(
      height: height,
      child: Material(
        color: colors.surface,
        elevation: .3,
        shadowColor: Colors.black.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: BorderRadius.circular(12),
          child: Center(child: child),
        ),
      ),
    );
    if (semanticLabel != null) {
      key = Semantics(
          label: semanticLabel,
          button: true,
          excludeSemantics: true,
          onTap: onTap,
          onLongPress: onLongPress,
          child: key);
    }
    return key;
  }
}
