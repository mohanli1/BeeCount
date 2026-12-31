import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

enum BeeBudgetTone { normal, warning, danger, exceeded }

Color _budgetColor(BuildContext context, BeeBudgetTone tone) => switch (tone) {
      BeeBudgetTone.normal => const Color(0xff25856d),
      BeeBudgetTone.warning => const Color(0xffd79b27),
      _ => Theme.of(context).colorScheme.error,
    };

class BeeBudgetProgress extends StatelessWidget {
  const BeeBudgetProgress(
      {super.key,
      required this.progress,
      required this.tone,
      required this.label,
      this.height = 8,
      this.accentForNormal = false});
  final double progress, height;
  final bool accentForNormal;
  final BeeBudgetTone tone;
  final String label;
  @override
  Widget build(BuildContext context) {
    final color = accentForNormal && tone == BeeBudgetTone.normal
        ? Theme.of(context).colorScheme.primary
        : _budgetColor(context, tone);
    return Semantics(
        label: label,
        child: ExcludeSemantics(
            child: LinearProgressIndicator(
                value: progress.isFinite ? progress.clamp(0, 1) : 0,
                minHeight: height,
                color: color,
                backgroundColor: color.withValues(alpha: .14),
                borderRadius: BorderRadius.circular(height / 2))));
  }
}

/// Prepared monetary strings and original usage status come from the App.
class BeeBudgetOverview extends StatelessWidget {
  const BeeBudgetOverview(
      {super.key,
      required this.title,
      required this.amount,
      required this.totalLabel,
      required this.usedLabel,
      required this.used,
      required this.remainingLabel,
      required this.remaining,
      required this.daysLabel,
      required this.dailyLabel,
      required this.progress,
      required this.progressLabel,
      required this.tone,
      required this.editLabel,
      this.onEdit,
      this.negativeRemaining = false});
  final String title,
      amount,
      totalLabel,
      usedLabel,
      used,
      remainingLabel,
      remaining,
      daysLabel,
      dailyLabel,
      editLabel,
      progressLabel;
  final double progress;
  final bool negativeRemaining;
  final BeeBudgetTone tone;
  final VoidCallback? onEdit;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), statusColor = _budgetColor(context, tone);
    Widget money(String value, double size,
            {Color? color, Alignment alignment = Alignment.centerLeft}) =>
        FittedBox(
            fit: BoxFit.scaleDown,
            alignment: alignment,
            child: Text(value,
                style: TextStyle(
                    fontSize: size,
                    height: 1.2,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.5,
                    color: color,
                    fontFeatures: const [FontFeature.tabularFigures()])));
    Widget caption(String text) => Text(text,
        style: TextStyle(fontSize: 11, height: 1.5, color: theme.hintColor));
    return BeeSurface(
        padding: const EdgeInsets.all(20),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(children: [
                Expanded(
                    child: Text(title,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600))),
                if (onEdit != null)
                  TextButton(onPressed: onEdit, child: Text(editLabel))
              ])),
          const SizedBox(height: 12),
          LayoutBuilder(builder: (context, box) {
            final ringSize = box.maxWidth < 290 ? 104.0 : 128.0;
            final color = tone == BeeBudgetTone.normal
                ? theme.colorScheme.primary
                : statusColor;
            return Row(children: [
              SizedBox.square(
                  key: const ValueKey('budget-usage-ring'),
                  dimension: ringSize,
                  child: Semantics(
                      label: '$usedLabel $progressLabel',
                      child: ExcludeSemantics(
                          child: Stack(alignment: Alignment.center, children: [
                        Positioned.fill(
                            child: Padding(
                                padding: const EdgeInsets.all(5),
                                child: CircularProgressIndicator(
                                    value: progress.isFinite
                                        ? progress.clamp(0, 1)
                                        : 0,
                                    strokeWidth: 10,
                                    color: color,
                                    backgroundColor:
                                        color.withValues(alpha: .14)))),
                        Padding(
                            padding: const EdgeInsets.all(22),
                            child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      caption(usedLabel),
                                      const SizedBox(height: 4),
                                      money(progressLabel, 24,
                                          alignment: Alignment.center)
                                    ])))
                      ])))),
              const SizedBox(width: 18),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                    caption(remainingLabel),
                    const SizedBox(height: 5),
                    money(remaining, 24,
                        color:
                            negativeRemaining ? theme.colorScheme.error : null),
                    const SizedBox(height: 8),
                    caption('$totalLabel $amount')
                  ]))
            ]);
          }),
          const SizedBox(height: 18),
          Divider(height: 1, color: BeeCardTheme.of(context).divider),
          const SizedBox(height: 16),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  caption(usedLabel),
                  const SizedBox(height: 5),
                  money(used, 20)
                ])),
            const SizedBox(width: 16),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                  caption(daysLabel),
                  const SizedBox(height: 5),
                  Text(dailyLabel,
                      textAlign: TextAlign.end,
                      style: const TextStyle(
                          fontSize: 13,
                          height: 1.4,
                          fontWeight: FontWeight.w500))
                ]))
          ])
        ]));
  }
}

class BeeBudgetCategoryRow extends StatelessWidget {
  const BeeBudgetCategoryRow(
      {super.key,
      required this.name,
      required this.amounts,
      required this.percent,
      required this.progress,
      required this.tone,
      required this.icon,
      this.onTap});
  final String name, amounts, percent;
  final double progress;
  final BeeBudgetTone tone;
  final Widget icon;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Semantics(
      container: true,
      button: onTap != null,
      label: '$name · $percent · $amounts',
      onTap: onTap,
      child: ExcludeSemantics(
          child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(13),
              child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 80),
                  child: Padding(
                      padding: const EdgeInsets.symmetric(
                          vertical: 12, horizontal: 2),
                      child: Row(children: [
                        Container(
                            width: 36,
                            height: 36,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                                color: BeeCardTheme.of(context).soft,
                                borderRadius: BorderRadius.circular(12)),
                            child: icon),
                        const SizedBox(width: 12),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                              Row(children: [
                                Expanded(
                                    child: Text(name,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            fontSize: 14,
                                            height: 1.4,
                                            fontWeight: FontWeight.w500))),
                                const SizedBox(width: 8),
                                Text(percent,
                                    style: TextStyle(
                                        fontSize: 13,
                                        height: 1.4,
                                        fontWeight: FontWeight.w600,
                                        color: _budgetColor(context, tone)))
                              ]),
                              const SizedBox(height: 8),
                              BeeBudgetProgress(
                                  progress: progress,
                                  tone: tone,
                                  label: percent,
                                  height: 6),
                              const SizedBox(height: 5),
                              Text(amounts,
                                  style: TextStyle(
                                      fontSize: 12,
                                      height: 1.4,
                                      color: Theme.of(context).hintColor))
                            ]))
                      ]))))));
}

/// 预算编辑页的本地化文案集合（薄荷风格布局）。由 App 注入，组件不内置文案。
class BeeBudgetEditorLabels {
  const BeeBudgetEditorLabels(
      {required this.period,
      required this.statType,
      required this.statExpense,
      required this.statIncome,
      required this.category,
      required this.name,
      required this.nameHint,
      required this.txAmount,
      required this.txAny,
      required this.txRange,
      required this.txMinHint,
      required this.txMaxHint,
      required this.repeat,
      required this.repeatHint,
      required this.repeatTimes,
      required this.timesUnit});
  final String period,
      statType,
      statExpense,
      statIncome,
      category,
      name,
      nameHint,
      txAmount,
      txAny,
      txRange,
      txMinHint,
      txMaxHint,
      repeat,
      repeatHint,
      repeatTimes,
      timesUnit;
}

/// The App supplies the existing identity, permitted type choices and drafts.
class BeeBudgetEditorForm extends StatelessWidget {
  const BeeBudgetEditorForm(
      {super.key,
      required this.amountController,
      required this.type,
      required this.totalLabel,
      required this.categoryTypeLabel,
      required this.categoryLabel,
      required this.categoryHint,
      required this.amountLabel,
      required this.amountHint,
      required this.symbol,
      this.categoryName,
      this.categoryIcon,
      this.amountError,
      this.onType,
      this.onCategory,
      this.onAmountChanged,
      this.editing = false,
      this.totalUnavailable = false,
      this.enabled = true,
      this.mintLayout = false,
      this.labels,
      this.startMonth,
      this.endMonth,
      this.onStartMonth,
      this.onEndMonth,
      this.statType = 'expense',
      this.onStatType,
      this.categoryNames = const [],
      this.onRemoveCategoryIndex,
      this.nameController,
      this.periodError,
      this.txRangeEnabled = false,
      this.onTxRangeChanged,
      this.minAmountController,
      this.maxAmountController,
      this.rangeError,
      this.repeatEnabled = false,
      this.onRepeatChanged,
      this.repeatCount = 1,
      this.onRepeatCountChanged,
      this.showRepeat = false});
  final TextEditingController amountController;
  final String type,
      totalLabel,
      categoryTypeLabel,
      categoryLabel,
      categoryHint,
      amountLabel,
      amountHint,
      symbol;
  final String? categoryName, amountError;
  final Widget? categoryIcon;
  final bool editing, totalUnavailable, enabled;

  /// 薄荷风格布局开关：为 false 时保留旧的类型/金额两卡布局。
  final bool mintLayout;
  final BeeBudgetEditorLabels? labels;
  final DateTime? startMonth, endMonth;
  final ValueChanged<DateTime>? onStartMonth, onEndMonth;
  final String statType;
  final ValueChanged<String>? onStatType;
  final List<String> categoryNames;
  final ValueChanged<int>? onRemoveCategoryIndex;
  final TextEditingController? nameController;
  final String? periodError;
  final bool txRangeEnabled;
  final ValueChanged<bool>? onTxRangeChanged;
  final TextEditingController? minAmountController, maxAmountController;
  final String? rangeError;
  final bool repeatEnabled, showRepeat;
  final ValueChanged<bool>? onRepeatChanged;
  final int repeatCount;
  final ValueChanged<int>? onRepeatCountChanged;
  final ValueChanged<String>? onType, onAmountChanged;
  final VoidCallback? onCategory;

  @override
  Widget build(BuildContext context) =>
      !mintLayout || labels == null ? _legacy(context) : _mint(context);

  Widget _legacy(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (!editing) ...[
          BeeSurface(
              child: BeeSegmented<String>(items: [
            BeeSegment('total', totalLabel, enabled: !totalUnavailable),
            BeeSegment('category', categoryTypeLabel)
          ], value: type, onChanged: enabled ? onType : null)),
          const SizedBox(height: 12)
        ],
        if (type == 'category') ...[
          BeeSurface(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
              child: BeeMenuRow(
                  title: categoryLabel,
                  subtitle: categoryName ?? categoryHint,
                  leading:
                      categoryIcon ?? const BeeLineIcon('Shapes', size: 20),
                  onTap: enabled && !editing ? onCategory : null)),
          const SizedBox(height: 12)
        ],
        BeeSurface(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
              Text(amountLabel,
                  style: TextStyle(
                      fontSize: 14,
                      height: 1.4,
                      color: Theme.of(context).hintColor)),
              const SizedBox(height: 12),
              TextField(
                  controller: amountController,
                  enabled: enabled,
                  onChanged: onAmountChanged,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  textInputAction: TextInputAction.done,
                  inputFormatters: const [
                    BeeDecimalInputFormatter(maxFractionDigits: 2)
                  ],
                  style: const TextStyle(
                      fontSize: 24, height: 1.4, fontWeight: FontWeight.w600),
                  decoration: InputDecoration(
                      prefixText: '$symbol ',
                      hintText: amountHint,
                      constraints: const BoxConstraints(minHeight: 64),
                      filled: false,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      border: InputBorder.none,
                      contentPadding:
                          const EdgeInsets.symmetric(vertical: 12))),
              if (amountError != null) ...[
                const SizedBox(height: 8),
                Semantics(
                    liveRegion: true,
                    child: Text(amountError!,
                        style: TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            color: Theme.of(context).colorScheme.error)))
              ]
            ]))
      ]);

  Widget _fieldLabel(BuildContext context, String text) => Text(text,
      style: TextStyle(
          fontSize: 14, height: 1.4, color: Theme.of(context).hintColor));

  Widget _errorText(BuildContext context, String text) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(
          liveRegion: true,
          child: Text(text,
              style: TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: Theme.of(context).colorScheme.error))));

  Widget _mint(BuildContext context) {
    final l = labels!;
    final hintColor = Theme.of(context).hintColor;
    final now = DateTime.now();
    final start = startMonth ?? DateTime(now.year, now.month);
    final end = endMonth ?? start;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      // 1) 预算期间
      BeeSurface(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
            _fieldLabel(context, l.period),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                  child: _BudgetMonthStepper(
                      month: start,
                      enabled: enabled,
                      keyPrefix: 'budget-start',
                      onChanged: onStartMonth)),
              Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text('~',
                      style: TextStyle(fontSize: 14, color: hintColor))),
              Expanded(
                  child: _BudgetMonthStepper(
                      month: end,
                      enabled: enabled,
                      keyPrefix: 'budget-end',
                      onChanged: onEndMonth))
            ]),
            if (periodError != null) _errorText(context, periodError!)
          ])),
      const SizedBox(height: 12),
      // 2) 统计类型 / 预算分类 / 预算名称
      BeeSurface(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
            Row(children: [
              _fieldLabel(context, l.statType),
              const SizedBox(width: 12),
              Expanded(
                  child: BeeSegmented<String>(
                      dense: true,
                      items: [
                    BeeSegment('expense', l.statExpense),
                    BeeSegment('income', l.statIncome)
                  ],
                      value: statType,
                      onChanged: enabled ? onStatType : null))
            ]),
            const SizedBox(height: 4),
            BeeMenuRow(
                title: l.category,
                subtitle: categoryNames.isEmpty
                    ? categoryHint
                    : categoryNames.join('、'),
                leading:
                    categoryIcon ?? const BeeLineIcon('Shapes', size: 20),
                onTap: enabled ? onCategory : null),
            if (categoryNames.isNotEmpty && onRemoveCategoryIndex != null)
              Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 4),
                  child: Wrap(spacing: 8, runSpacing: 6, children: [
                    for (var i = 0; i < categoryNames.length; i++)
                      BeeChoiceChip(
                          label: categoryNames[i],
                          compact: true,
                          selected: true,
                          onSelected: enabled
                              ? (_) => onRemoveCategoryIndex!(i)
                              : null)
                  ])),
            const SizedBox(height: 10),
            _fieldLabel(context, l.name),
            if (nameController != null)
              TextField(
                  controller: nameController,
                  enabled: enabled,
                  textInputAction: TextInputAction.done,
                  inputFormatters: [
                    LengthLimitingTextInputFormatter(30)
                  ],
                  style: const TextStyle(fontSize: 16, height: 1.4),
                  decoration: InputDecoration(
                      hintText: l.nameHint,
                      isDense: true,
                      filled: false,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      border: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(vertical: 8)))
          ])),
      const SizedBox(height: 12),
      // 3) 预算金额
      BeeSurface(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
            _fieldLabel(context, amountLabel),
            const SizedBox(height: 12),
            TextField(
                controller: amountController,
                enabled: enabled,
                onChanged: onAmountChanged,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                textInputAction: TextInputAction.done,
                inputFormatters: const [
                  BeeDecimalInputFormatter(maxFractionDigits: 2)
                ],
                style: const TextStyle(
                    fontSize: 24, height: 1.4, fontWeight: FontWeight.w600),
                decoration: InputDecoration(
                    prefixText: '$symbol ',
                    hintText: amountHint,
                    constraints: const BoxConstraints(minHeight: 64),
                    filled: false,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 12))),
            if (amountError != null) _errorText(context, amountError!)
          ])),
      const SizedBox(height: 12),
      // 4) 交易金额限制
      BeeSurface(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
            _fieldLabel(context, l.txAmount),
            const SizedBox(height: 10),
            BeeSegmented<String>(
                dense: true,
                items: [
                  BeeSegment('any', l.txAny),
                  BeeSegment('range', l.txRange)
                ],
                value: txRangeEnabled ? 'range' : 'any',
                onChanged: enabled
                    ? (v) => onTxRangeChanged?.call(v == 'range')
                    : null),
            if (txRangeEnabled) ...[
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                    child: _BudgetRangeInput(
                        controller: minAmountController,
                        hint: l.txMinHint,
                        symbol: symbol,
                        enabled: enabled)),
                Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text('~',
                        style: TextStyle(fontSize: 14, color: hintColor))),
                Expanded(
                    child: _BudgetRangeInput(
                        controller: maxAmountController,
                        hint: l.txMaxHint,
                        symbol: symbol,
                        enabled: enabled))
              ]),
              if (rangeError != null) _errorText(context, rangeError!)
            ]
          ])),
      if (showRepeat) ...[
        const SizedBox(height: 12),
        BeeSurface(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  BeeToggleRow(
                      title: l.repeat,
                      subtitle: l.repeatHint,
                      leading: const BeeLineIcon('Repeat2', size: 20),
                      value: repeatEnabled,
                      onChanged: enabled ? onRepeatChanged : null),
                  if (repeatEnabled)
                    Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                        child: Row(children: [
                          Expanded(
                              child: Text(l.repeatTimes,
                                  style: const TextStyle(fontSize: 14))),
                          _BudgetStepButton(
                              key: const ValueKey('budget-repeat-minus'),
                              icon: 'CircleMinus',
                              enabled: enabled && repeatCount > 1,
                              onTap: () =>
                                  onRepeatCountChanged?.call(repeatCount - 1)),
                          SizedBox(
                              width: 36,
                              child: Center(
                                  child: Text('$repeatCount',
                                      style: const TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600)))),
                          _BudgetStepButton(
                              key: const ValueKey('budget-repeat-plus'),
                              icon: 'CirclePlus',
                              enabled: enabled && repeatCount < 24,
                              onTap: () =>
                                  onRepeatCountChanged?.call(repeatCount + 1)),
                          const SizedBox(width: 6),
                          Text(l.timesUnit,
                              style: TextStyle(fontSize: 13, color: hintColor))
                        ]))
                ]))
      ]
    ]);
  }
}

String _budgetMonthText(DateTime m) =>
    '${m.year.toString().padLeft(4, '0')}-${m.month.toString().padLeft(2, '0')}';

class _BudgetMonthStepper extends StatelessWidget {
  const _BudgetMonthStepper(
      {required this.month,
      required this.enabled,
      required this.keyPrefix,
      required this.onChanged});
  final DateTime month;
  final bool enabled;
  final String keyPrefix;
  final ValueChanged<DateTime>? onChanged;

  @override
  Widget build(BuildContext context) {
    final cards = BeeCardTheme.of(context);
    final canChange = enabled && onChanged != null;
    Widget arrow(String icon, String suffix, DateTime target) => Semantics(
        button: true,
        enabled: canChange,
        child: InkWell(
            key: ValueKey('$keyPrefix-$suffix'),
            borderRadius: BorderRadius.circular(10),
            onTap: canChange ? () => onChanged!(target) : null,
            child: SizedBox(
                width: 32,
                height: 44,
                child: Center(
                    child: Opacity(
                        opacity: canChange ? 1 : .35,
                        child: BeeLineIcon(icon, size: 16))))));
    return Container(
        decoration: BoxDecoration(
            color: cards.soft, borderRadius: BorderRadius.circular(13)),
        child: Row(children: [
          arrow('ChevronLeft', 'prev', DateTime(month.year, month.month - 1)),
          Expanded(
              child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(_budgetMonthText(month),
                      style: const TextStyle(
                          fontSize: 14,
                          height: 1.4,
                          fontWeight: FontWeight.w600)))),
          arrow('ChevronRight', 'next', DateTime(month.year, month.month + 1))
        ]));
  }
}

class _BudgetRangeInput extends StatelessWidget {
  const _BudgetRangeInput(
      {required this.controller,
      required this.hint,
      required this.symbol,
      required this.enabled});
  final TextEditingController? controller;
  final String hint, symbol;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Container(
      decoration: BoxDecoration(
          color: BeeCardTheme.of(context).soft,
          borderRadius: BorderRadius.circular(13)),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: TextField(
          controller: controller,
          enabled: enabled,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textInputAction: TextInputAction.done,
          inputFormatters: const [BeeDecimalInputFormatter(maxFractionDigits: 2)],
          style: const TextStyle(fontSize: 15, height: 1.4),
          decoration: InputDecoration(
              prefixText: '$symbol ',
              hintText: hint,
              isDense: true,
              filled: false,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: 12))));
}

class _BudgetStepButton extends StatelessWidget {
  const _BudgetStepButton(
      {super.key,
      required this.icon,
      required this.enabled,
      required this.onTap});
  final String icon;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
      button: true,
      enabled: enabled,
      child: InkWell(
          borderRadius: BorderRadius.circular(13),
          onTap: enabled ? onTap : null,
          child: SizedBox(
              width: 40,
              height: 44,
              child: Center(
                  child: Opacity(
                      opacity: enabled ? 1 : .35,
                      child: BeeLineIcon(icon, size: 22))))));
}
