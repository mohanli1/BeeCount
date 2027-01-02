import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';

import '../../../utils/account_type_utils.dart';

/// 账户图标选择器。
///
/// 返回值语义：
/// - `null` —— 用户取消，不改动
/// - `''`   —— 清除自定义图标，回落「跟随账户类型」
/// - `svg:<type>` / `md:<name>` —— 选中的图标
///
/// [type] 当前账户类型，用于展示「跟随类型」那一项是什么样子。
Future<String?> showAccountIconPicker(
  BuildContext context, {
  required String type,
  String? current,
}) {
  return showBeeSheet<String>(
    context,
    title: '选择账户图标',
    child: _AccountIconPickerBody(type: type, current: current),
  );
}

class _AccountIconPickerBody extends StatelessWidget {
  const _AccountIconPickerBody({required this.type, this.current});

  final String type;
  final String? current;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final hint = Theme.of(context).hintColor;
    final isDefault = current == null || current!.isEmpty;

    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionLabel(context, '银行 / 支付 / 电商 / 信用付'),
          const SizedBox(height: 8),
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (final entry in accountBrandIcons.entries)
              _tile(
                context,
                selected: current == 'brand:${entry.key}',
                primary: primary,
                label: entry.value,
                iconBuilder: (size) => AccountTypeIcon(
                  type: type,
                  icon: 'brand:${entry.key}',
                  size: size,
                ),
                onTap: () => Navigator.pop(context, 'brand:${entry.key}'),
              ),
          ]),
          const SizedBox(height: 20),
          _sectionLabel(context, '通用图标'),
          const SizedBox(height: 8),
          Wrap(spacing: 10, runSpacing: 10, children: [
            _tile(
              context,
              selected: isDefault,
              primary: primary,
              label: '跟随类型',
              iconBuilder: (size) => AccountTypeIcon(type: type, size: size),
              onTap: () => Navigator.pop(context, isDefault ? null : ''),
            ),
            for (final t in accountSvgIconTypes)
              _tile(
                context,
                selected: current == 'svg:$t',
                primary: primary,
                label: getAccountTypeLabel(context, t),
                iconBuilder: (size) => AccountTypeIcon(type: t, size: size),
                onTap: () => Navigator.pop(context, 'svg:$t'),
              ),
          ]),
          const SizedBox(height: 20),
          _sectionLabel(context, '更多图标'),
          const SizedBox(height: 8),
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (final entry in accountMaterialIcons.entries)
              _tile(
                context,
                selected: current == 'md:${entry.key}',
                primary: primary,
                label: accountMaterialIconLabels[entry.key] ?? entry.key,
                iconBuilder: (size) => AccountTypeIcon(
                  type: type,
                  icon: 'md:${entry.key}',
                  size: size,
                ),
                onTap: () => Navigator.pop(context, 'md:${entry.key}'),
              ),
          ]),
          const SizedBox(height: 16),
          Text(
            '「跟随类型」会随账户类型自动变图标；选了具体图标后，这个账户就用它自己的，'
            '同类型账户也能一眼分开。',
            style: TextStyle(fontSize: 12, color: hint, height: 1.4),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String text) => Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).hintColor,
        ),
      );

  Widget _tile(
    BuildContext context, {
    required bool selected,
    required Color primary,
    required String label,
    required Widget Function(double size) iconBuilder,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      width: 74,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? primary : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              iconBuilder(26),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: selected ? primary : Theme.of(context).hintColor,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
