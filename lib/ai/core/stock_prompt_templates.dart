/// 出厂默认提示词模板的历史指纹表。
///
/// 为什么需要:AI 提示词编辑页允许把当前模板整段保存到本地
/// (`ai_custom_prompt`),而 [PromptBuilder.build] 的策略是「存过自定义模板就
/// 整段替换默认模板」。用户只要在旧版本点过一次保存 —— 哪怕一个字都没改 ——
/// 之后升级就再也用不上新的默认模板:界面里显示的仍是旧提示词,模型自然继续
/// 按旧规则输出(实测 0.9.41 新规则在真机上完全没送达模型)。
///
/// 这里登记历代出厂默认模板的**全文指纹**(FNV-1a 32 位,输入为统一换行、去首尾
/// 空白后的全文)。保存的模板逐字命中时判定为「没真正自定义过」,按未自定义
/// 处理,自动跟随当前默认模板;只要用户改过一个字,指纹就不匹配,仍尊重用户
/// 的自定义模板。
class StockPromptTemplates {
  StockPromptTemplates._();

  /// 历代出厂默认模板指纹。
  static const Set<String> fingerprints = {
    '4f40cc55', // 上游 v4.2.0(fork 起点)默认模板
    'a34d7276', // v46 支付链路默认模板(0.9.35 ~ 0.9.39)
    'e1e212dd', // 0.9.40+52 默认模板(discount 强化版)
    '53870be3', // 0.9.40+53 ~ 0.9.40+54 默认模板(瘦身版)
    '3238a40f', // 0.9.41+55 默认模板(重建版,含红包规则)
    'b6d5474a', // 0.9.43+58 默认模板(P0 版:金额保留小数点/不猜账户与渠道/淘宝无付款方式示例)
    '9db72dab', // 0.9.44+59 短暂默认模板(餐饮时段提示词版,0.9.45 已回退为 P0 版并改为纯本地分类)
    '7b4d498d', // 0.9.46 默认模板(移除餐饮时段提示词,餐饮时段改纯本地分类;P0 其余不变)
  };

  /// 文本的内容指纹(FNV-1a 32 位,按 UTF-16 code unit 计算)。
  static String fingerprintOf(String text) {
    final normalized = text.replaceAll('\r\n', '\n').trim();
    var hash = 0x811c9dc5;
    for (final unit in normalized.codeUnits) {
      hash = (hash ^ unit) * 0x01000193 & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  /// 本地保存的模板是否只是某个历史版本的出厂默认(= 用户从未真正改过)。
  static bool isStockDefault(String? saved) {
    if (saved == null || saved.trim().isEmpty) return false;
    return fingerprints.contains(fingerprintOf(saved));
  }
}
