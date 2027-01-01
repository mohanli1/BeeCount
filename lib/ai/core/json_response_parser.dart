import 'dart:convert';

import '../../services/system/logger_service.dart';
import 'bill_info.dart';

/// AI 响应 JSON 解析器。
///
/// 容错策略(应对 AI 实际吐出的各种花样):
/// - **JSON 数组**:`[{...}, {...}]` 是默认 prompt 期望的格式
/// - **单 JSON 对象**:`{...}` 兼容老用户自定义 prompt
/// - **Markdown 包裹**:` ```json ... ``` ` 通过 balanced-block 提取自动跳过
/// - **trailing comma**:`{,}` / `[,]` AI 偶发生成 JSON5 风格,清理后再 parse
/// - **统一 sanitize**:amount 缺失/为 0 的丢弃;time 缺失/不可解析的兜底当前时间
///
/// 渠道层信任 `parse` 的输出 —— 返回的 list 已经做过 amount 校验和 time 兜底,
/// 可直接逐笔入库,**不需要**再做 `where((b) => b.amount != null && ...)` 之类
/// 的二次过滤。
class JsonResponseParser {
  static const String _tag = 'JsonResponseParser';

  const JsonResponseParser();

  /// 解析 AI 响应文本为 `List<BillInfo>`。返回空 list 表示无有效账单。
  List<BillInfo> parse(String response) {
    logger.debug(_tag, '原始响应: $response');

    // 数组路径优先 —— 新默认 prompt 期望此格式
    final arrayBlock = _extractBalancedBlock(response, '[', ']');
    if (arrayBlock != null) {
      try {
        final decoded = jsonDecode(_cleanupJson(arrayBlock));
        if (decoded is List) {
          final bills = <BillInfo>[];
          final hints = <String>[];
          for (var i = 0; i < decoded.length; i++) {
            final item = decoded[i];
            if (item is! Map<String, dynamic>) {
              logger.warning(_tag, '数组第 ${i + 1} 项不是对象,跳过: $item');
              continue;
            }
            try {
              final raw = BillInfo.fromJson(item);
              _warnIfCurrencyDropped(item, raw);
              final sanitized = _sanitize(raw);
              if (sanitized == null) {
                logger
                    .warning(_tag, '数组第 ${i + 1} 项金额无效,跳过: ${raw.toJson()}');
                continue;
              }
              bills.add(sanitized);
              hints.add(_rawHint(item));
            } catch (e) {
              logger.warning(_tag, '数组第 ${i + 1} 项解析失败,跳过: $e');
            }
          }
          if (bills.isNotEmpty) {
            final normalized = _collapseRedPacketDetail(bills, hints);
            logger.info(_tag, '账单提取成功(数组): ${bills.length} 笔'
                '${normalized.length != bills.length ? '（红包详情页兜底收敛为 ${normalized.length} 笔）' : ''}');
            return normalized;
          }
          logger.warning(_tag, '数组中没有有效账单项');
          // 不直接 return,fallback 到单对象路径(防 AI 把单笔写成 `[]` 又附 `{...}`)
        }
      } catch (e) {
        logger.warning(_tag, '数组 JSON 解析失败,尝试单对象 fallback: $e');
      }
    }

    // Fallback: 单对象(旧格式 / 用户自定义老 prompt)
    final objectBlock = _extractBalancedBlock(response, '{', '}');
    if (objectBlock == null) {
      logger.warning(_tag, '响应中没有找到 JSON: $response');
      return const [];
    }
    try {
      final json = jsonDecode(_cleanupJson(objectBlock)) as Map<String, dynamic>;
      final raw = BillInfo.fromJson(json);
      _warnIfCurrencyDropped(json, raw);
      final sanitized = _sanitize(raw);
      if (sanitized == null) {
        logger.warning(_tag, '单对象金额无效: ${raw.toJson()}');
        return const [];
      }
      logger.info(_tag, '账单提取成功(单对象): $sanitized');
      return [sanitized];
    } catch (e) {
      logger.warning(_tag, '单对象 JSON 解析失败: $e');
      return const [];
    }
  }

  /// AI 给了币种但解析不出来时留一条 warning。
  ///
  /// 这条日志的价值:币种解析失败是**静默降级**成账本本位币的(A5 不阻断),
  /// 用户只会看到「1200 日元被记成 1200 元」这种结果,没有日志根本没法判断
  /// 是模型没填、还是填了个我们不认的写法(实测「美元」失效就卡在这一步:
  /// 模型回的是 `"$"`,被歧义保护丢掉了)。
  void _warnIfCurrencyDropped(Map<String, dynamic> json, BillInfo bill) {
    if (bill.currency != null) return;
    final raw = json['currency'] ?? json['currency_code'] ?? json['currencyCode'];
    if (raw == null || (raw is String && raw.trim().isEmpty)) return;
    logger.warning(
        _tag, '币种「$raw」无法解析成 ISO 代码,本笔按账本本位币入账');
  }

  /// 单笔统一校验 + 兜底。
  ///
  /// 返回 null = 该笔应丢弃(amount 缺失或为 0);
  /// 返回非 null = 已修正(time 缺失填当前时间),可直接入库。
  BillInfo? _sanitize(BillInfo bill) {
    final amt = bill.amount;
    if (amt == null || amt.abs() <= 0) return null;
    // v49 优惠归一化（只动 discountAmount，绝不影响 amount 的符号/数值）：
    // - 非数字 / NaN / infinity / 0 → null（模型吐 "无"/"NaN"/0 都按无优惠）；
    // - 负数（模型把「立减 -2.50」原样吐出）→ 取绝对值作为正数优惠；
    // - 显式 income / transfer → 强制清空；type==null 先保留，
    //   由 BillCreationService 按最终 transactionType 决定是否入库。
    var discount = bill.discountAmount;
    if (discount != null) {
      if (!discount.isFinite || discount == 0) {
        discount = null;
      } else {
        discount = discount.abs();
        if (bill.type == BillType.income || bill.type == BillType.transfer) {
          discount = null;
        }
      }
    }
    return bill.copyWith(
      time: bill.time ?? DateTime.now(),
      discountAmount: discount,
      clearDiscountAmount: discount == null,
    );
  }

  /// 从原始 JSON 项里收集模型额外写的说明文字(如已从提示词删除、模型仍习惯吐出的
  /// `reason`),只用于红包兜底判断方向,不参与落库。
  String _rawHint(Map<String, dynamic> item) {
    const keys = ['reason', 'note', 'merchant', 'description', 'title'];
    final buf = StringBuffer();
    for (final k in keys) {
      final v = item[k];
      if (v is String && v.trim().isNotEmpty) buf.write('$v ');
    }
    return buf.toString();
  }

  static const List<String> _redPacketCategoryKeys = [
    '红包',
    '紅包',
    '礼金',
    '禮金',
    '压岁',
    '壓歲',
    '利是',
  ];

  bool _isRedPacketCategory(String? category) {
    final c = (category ?? '').trim();
    if (c.isEmpty) return false;
    for (final k in _redPacketCategoryKeys) {
      if (c.contains(k)) return true;
    }
    return false;
  }

  /// 红包详情页兜底(v56)。
  ///
  /// 实测 glm-4v-flash 读「我收到的群红包」详情页时,会把顶部大号金额(我领到的)
  /// 加上下方「领取记录」里每个成员的金额,逐项输出成 N 笔支出(0.9.41 真机日志:
  /// 5.13 元红包 → 8 笔支出合计 24.48,分类还因「红包」模糊匹配落到支出「发红包」)。
  /// 提示词已写规则,但小模型不保证遵守,这里用代码兜底。
  ///
  /// 触发条件(全部满足才动,宁可不触发也不误伤真实多笔账单):
  /// - ≥3 笔;全部 expense;分类全命中红包类词;备注全空;
  /// - 账户、渠道、币种完全一致(同一页面同一批)。
  ///
  /// 收敛规则:只保留第 1 笔(模型按页面从上到下输出,首项即顶部大号金额),金额取
  /// 绝对值。方向:模型残留文字里有「收到/已存入/领到/抢到」→ 收入,有「发出/
  /// 已发送/发给/待领取/已过期」→ 支出;都没有时比较金额 —— 其余项合计大于首项
  /// 说明下方是别人领的 → 收入,否则首项是红包总额 → 支出。
  List<BillInfo> _collapseRedPacketDetail(
      List<BillInfo> bills, List<String> hints) {
    if (bills.length < 3) return bills;
    final first = bills.first;
    final account = (first.account ?? '').trim();
    final channel = (first.paymentChannel ?? '').trim();
    for (final b in bills) {
      if (b.type != BillType.expense) return bills;
      if (!_isRedPacketCategory(b.category)) return bills;
      if ((b.note ?? '').trim().isNotEmpty) return bills;
      if ((b.account ?? '').trim() != account) return bills;
      if ((b.paymentChannel ?? '').trim() != channel) return bills;
      if (b.currency != first.currency) return bills;
    }
    final amount = (first.amount ?? 0).abs();
    if (amount <= 0) return bills;

    final hintText = hints.join(' ');
    bool hit(List<String> kws) => kws.any(hintText.contains);
    final received = hit(const ['收到', '已存入', '领到', '抢到', '收红包']);
    final sent = hit(const ['发出', '已发送', '发给', '我发', '待领取', '已过期']);
    final bool income;
    if (received && !sent) {
      income = true;
    } else if (sent && !received) {
      income = false;
    } else {
      var others = 0.0;
      for (final b in bills.skip(1)) {
        others += (b.amount ?? 0).abs();
      }
      income = others > amount + 0.005;
    }

    final merged = first.copyWith(
      amount: income ? amount : -amount,
      type: income ? BillType.income : BillType.expense,
      category: income ? '红包' : first.category,
      clearDiscountAmount: true,
    );
    logger.info(
      _tag,
      '红包详情页兜底: ${bills.length} 笔红包支出(首项 $amount) → 1 笔'
      '${income ? "收入" : "支出"} $amount',
    );
    return [merged];
  }

  /// JSON5 容错清理 —— 去除引号外的 trailing comma(如 `{,}` / `[,]`)。
  ///
  /// 简单状态机:进入引号内的字符全部原样保留(避免误删 note 字段里用户输入
  /// 的「苹果, 香蕉」这类合法逗号),引号外的 `,` 如果其后跟 `}` 或 `]`
  /// (空白容忍)则丢弃。
  String _cleanupJson(String input) {
    final out = StringBuffer();
    var inString = false;
    var escaped = false;
    for (var i = 0; i < input.length; i++) {
      final c = input[i];
      if (inString) {
        out.write(c);
        if (escaped) {
          escaped = false;
        } else if (c == '\\') {
          escaped = true;
        } else if (c == '"') {
          inString = false;
        }
        continue;
      }
      if (c == '"') {
        inString = true;
        out.write(c);
        continue;
      }
      if (c == ',') {
        var j = i + 1;
        while (j < input.length &&
            (input[j] == ' ' ||
                input[j] == '\t' ||
                input[j] == '\n' ||
                input[j] == '\r')) {
          j++;
        }
        if (j < input.length && (input[j] == '}' || input[j] == ']')) {
          continue;
        }
      }
      out.write(c);
    }
    return out.toString();
  }

  /// 从文本中提取首个**配对完整**的 `[...]` 或 `{...}` 块。
  ///
  /// brace-balance 计数 + 字符串字面量识别,可以穿过 markdown 包裹
  /// (\`\`\`json ... \`\`\`) 和前后多余的解释文字。
  String? _extractBalancedBlock(String text, String open, String close) {
    final start = text.indexOf(open);
    if (start < 0) return null;
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = start; i < text.length; i++) {
      final c = text[i];
      if (escaped) {
        escaped = false;
        continue;
      }
      if (c == '\\') {
        escaped = true;
        continue;
      }
      if (c == '"') {
        inString = !inString;
        continue;
      }
      if (inString) continue;
      if (c == open) {
        depth++;
      } else if (c == close) {
        depth--;
        if (depth == 0) return text.substring(start, i + 1);
      }
    }
    return null;
  }
}
