import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:beecount/ai/core/bill_info.dart';
import 'package:beecount/ai/core/json_response_parser.dart';

void main() {
  // logger 用了 MethodChannel + SharedPreferences,需要先 mock
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  group('JsonResponseParser', () {
    const parser = JsonResponseParser();

    test('数组格式:N 笔正确解析', () {
      const raw = '[{"amount":-30,"time":"2026-05-26T12:00:00","category":"餐饮","type":"expense"},'
          '{"amount":-50,"time":"2026-05-26T18:00:00","note":"水果","type":"expense"}]';
      final bills = parser.parse(raw);
      expect(bills, hasLength(2));
      expect(bills[0].amount, -30);
      expect(bills[0].category, '餐饮');
      expect(bills[1].note, '水果');
    });

    test('单对象格式:1 笔(老用户自定义 prompt 兼容)', () {
      const raw = '{"amount":-30,"time":"2026-05-26T12:00:00","category":"餐饮"}';
      final bills = parser.parse(raw);
      expect(bills, hasLength(1));
      expect(bills.first.amount, -30);
    });

    test('Markdown ```json 包裹', () {
      const raw = '```json\n[{"amount":-30,"time":"2026-05-26T12:00:00"}]\n```';
      final bills = parser.parse(raw);
      expect(bills, hasLength(1));
      expect(bills.first.amount, -30);
    });

    test('Trailing comma 容错(JSON5 风格)', () {
      const raw = '[\n'
          '  {\n'
          '    "amount": -30,\n'
          '    "time": "2026-05-26T12:00:00",\n'
          '    "note": ""\n'
          ',\n'
          '  }\n'
          ']';
      final bills = parser.parse(raw);
      expect(bills, hasLength(1));
      expect(bills.first.amount, -30);
    });

    test('字符串字面量内的逗号保留', () {
      const raw = '[{"amount":-30,"time":"2026-05-26T12:00:00","note":"苹果, 香蕉"}]';
      final bills = parser.parse(raw);
      expect(bills, hasLength(1));
      expect(bills.first.note, '苹果, 香蕉');
    });

    test('时间字符串内嵌空格 → strip 后 parse', () {
      // 原样不可 parse,strip 后 "2026-05-26T12:00:00" 可 parse
      const raw = '[{"amount":-30,"time":"2026-05-26 T 12:00:00"}]';
      final bills = parser.parse(raw);
      expect(bills, hasLength(1));
      expect(bills.first.time?.year, 2026);
    });

    test('时间不可解析 → sanitize 兜底当前时间', () {
      const raw = '[{"amount":-30,"time":"2222 - 2 2 - 2 T 7:17"}]';
      final before = DateTime.now();
      final bills = parser.parse(raw);
      final after = DateTime.now();
      expect(bills, hasLength(1));
      expect(bills.first.time, isNotNull);
      // 兜底时间应在 [before, after] 范围内
      expect(
        bills.first.time!.isAfter(before.subtract(const Duration(seconds: 1))),
        isTrue,
      );
      expect(
        bills.first.time!.isBefore(after.add(const Duration(seconds: 1))),
        isTrue,
      );
    });

    test('amount 缺失 → 丢弃', () {
      const raw = '[{"time":"2026-05-26T12:00:00","note":"无金额"}]';
      final bills = parser.parse(raw);
      expect(bills, isEmpty);
    });

    test('amount 为 0 → 丢弃', () {
      const raw = '[{"amount":0,"time":"2026-05-26T12:00:00"}]';
      final bills = parser.parse(raw);
      expect(bills, isEmpty);
    });

    test('多笔中部分缺 amount → 过滤后保留有效', () {
      const raw = '['
          '{"amount":-30,"time":"2026-05-26T12:00:00"},'
          '{"note":"无金额项"},'
          '{"amount":0,"time":"2026-05-26T18:00:00"},'
          '{"amount":-40,"time":"2026-05-26T19:00:00"}'
          ']';
      final bills = parser.parse(raw);
      expect(bills, hasLength(2));
      expect(bills[0].amount, -30);
      expect(bills[1].amount, -40);
    });

    test('完全无 JSON → 空列表', () {
      const raw = '抱歉,我无法识别这条信息';
      final bills = parser.parse(raw);
      expect(bills, isEmpty);
    });

    test('空字符串 → 空列表', () {
      final bills = parser.parse('');
      expect(bills, isEmpty);
    });

    test('JSON 前后有解释文字 → 仍能提取', () {
      const raw = '好的,识别结果如下:[{"amount":-30,"time":"2026-05-26T12:00:00"}] 共 1 笔。';
      final bills = parser.parse(raw);
      expect(bills, hasLength(1));
      expect(bills.first.amount, -30);
    });

    test('数组中混入非对象项 → 跳过非对象,保留有效', () {
      const raw = '['
          '"乱字符串",'
          '{"amount":-30,"time":"2026-05-26T12:00:00"},'
          '42'
          ']';
      final bills = parser.parse(raw);
      expect(bills, hasLength(1));
      expect(bills.first.amount, -30);
    });

    test('AI 类型字段中英文兼容', () {
      const raw = '['
          '{"amount":-30,"time":"2026-05-26T12:00:00","type":"支出"},'
          '{"amount":100,"time":"2026-05-26T12:00:00","type":"INCOME"},'
          '{"amount":50,"time":"2026-05-26T12:00:00","type":"轉帳"}'
          ']';
      final bills = parser.parse(raw);
      expect(bills, hasLength(3));
      expect(bills[0].type, BillType.expense);
      expect(bills[1].type, BillType.income);
      expect(bills[2].type, BillType.transfer);
    });

    test('字符串金额 + 中文时间不再被跳过(回归 issue #297)', () {
      // issue #297 原始响应:qwen-vl-ocr 把 amount 输出成字符串、time 用中文,
      // 还带 ```json 包裹。旧实现 amount `as num?` 强转抛 CastError → 整笔被
      // 跳过、记账失败。
      const raw = '```json\n'
          '[\n'
          '    {\n'
          '        "amount": "-800.00",\n'
          '        "time": "2026年5月29日 23:35:16",\n'
          '        "note": "转账-xxxxx",\n'
          '        "category": "转账",\n'
          '        "type": "expense",\n'
          '        "tag": []\n'
          '    }\n'
          ']\n'
          '```';
      final bills = parser.parse(raw);
      expect(bills, hasLength(1));
      expect(bills.first.amount, -800.0);
      expect(bills.first.time, DateTime(2026, 5, 29, 23, 35, 16));
      expect(bills.first.category, '转账');
    });
  });

  group('币种(智能记账多币种)', () {
    const parser = JsonResponseParser();

    test('ISO 代码原样带出', () {
      final bills = parser.parse('[{"amount":-45,"currency":"USD"}]');
      expect(bills.first.currency, 'USD');
    });

    test(r'AI 回符号 $ 也能解析成 USD', () {
      final bills = parser.parse(r'[{"amount":-45,"currency":"$"}]');
      expect(bills.first.currency, 'USD');
    });

    test('无法解析的币种 → 按缺失入账,但账单本身照常保留', () {
      // 静默降级(A5 不阻断),同时会打一条 warning 便于排查(_warnIfCurrencyDropped)
      final bills = parser.parse('[{"amount":-45,"currency":"喵"}]');
      expect(bills, hasLength(1));
      expect(bills.first.amount, -45.0);
      expect(bills.first.currency, isNull);
    });

    test('回归锁:没有 currency 字段的老输出照常解析', () {
      final bills = parser.parse('[{"amount":-45,"category":"餐饮"}]');
      expect(bills, hasLength(1));
      expect(bills.first.currency, isNull);
      expect(bills.first.category, '餐饮');
    });
  });

  group('优惠 discount(v49 保守方案)', () {
    const parser = JsonResponseParser();

    test('支出带优惠 → 保留正数，amount 仍是实付', () {
      final bills =
          parser.parse('[{"amount":-12.5,"type":"expense","discount":2.5}]');
      expect(bills, hasLength(1));
      expect(bills.single.amount, -12.5);
      expect(bills.single.discountAmount, 2.5);
    });

    test('支出优惠 -2.5 → 归一化成 2.5', () {
      final bills =
          parser.parse('[{"amount":-12.5,"type":"expense","discount":-2.5}]');
      expect(bills.single.amount, -12.5);
      expect(bills.single.discountAmount, 2.5);
    });

    test('优惠 0 / 非数字 / NaN / 缺失 → null，但账单仍保留', () {
      for (final raw in [
        '[{"amount":-12.5,"type":"expense","discount":0}]',
        '[{"amount":-12.5,"type":"expense","discount":"无"}]',
        '[{"amount":-12.5,"type":"expense","discount":"NaN"}]',
        '[{"amount":-12.5,"type":"expense"}]',
      ]) {
        final bills = parser.parse(raw);
        expect(bills, hasLength(1), reason: raw);
        expect(bills.single.amount, -12.5, reason: raw);
        expect(bills.single.discountAmount, isNull, reason: raw);
      }
    });

    test('收入 / 转账即使带 discount → discount 为 null', () {
      final income =
          parser.parse('[{"amount":45,"type":"income","discount":3}]');
      expect(income.single.discountAmount, isNull);
      expect(income.single.amount, 45);
      final transfer =
          parser.parse('[{"amount":100,"type":"transfer","discount":3}]');
      expect(transfer.single.discountAmount, isNull);
      expect(transfer.single.amount, 100);
    });

    test('缺 type 的支出带 discount → 保留（落库阶段再判断）', () {
      final bills = parser.parse('[{"amount":-12.5,"discount":1.88}]');
      expect(bills.single.type, isNull);
      expect(bills.single.amount, -12.5);
      expect(bills.single.discountAmount, 1.88);
    });
  });

  group('红包详情页兜底（v56）', () {
    const parser = JsonResponseParser();

    test('收到群红包详情页被模型拆成 8 笔支出 → 收敛为 1 笔收入 5.13', () {
      const raw = '''
[
 {"amount":-5.13,"time":"2027-01-01T14:11:00","reason":"收到红包","category":"发红包","type":"expense","account":"微信","channel":"微信支付"},
 {"amount":-1.73,"time":"2027-01-01T14:11:00","category":"红包","type":"expense","account":"微信","channel":"微信支付"},
 {"amount":-0.8,"time":"2027-01-01T14:11:00","category":"红包","type":"expense","account":"微信","channel":"微信支付"},
 {"amount":-3.61,"time":"2027-01-01T14:11:00","category":"红包","type":"expense","account":"微信","channel":"微信支付"},
 {"amount":-2.91,"time":"2027-01-01T14:11:00","category":"红包","type":"expense","account":"微信","channel":"微信支付"},
 {"amount":-4.14,"time":"2027-01-01T14:11:00","category":"红包","type":"expense","account":"微信","channel":"微信支付"},
 {"amount":-2.01,"time":"2027-01-01T14:11:00","category":"红包","type":"expense","account":"微信","channel":"微信支付"},
 {"amount":-4.15,"time":"2027-01-01T14:11:00","category":"红包","type":"expense","account":"微信","channel":"微信支付"}
]
''';
      final bills = parser.parse(raw);
      expect(bills, hasLength(1));
      expect(bills.single.amount, 5.13);
      expect(bills.single.type, BillType.income);
      expect(bills.single.category, '红包');
      expect(bills.single.discountAmount, isNull);
      expect(bills.single.account, '微信');
      expect(bills.single.paymentChannel, 'wechat');
      expect(bills.single.time, DateTime(2027, 1, 1, 14, 11));
    });

    test('我发出的红包被逐项列出 → 保持 1 笔支出（不翻成收入）', () {
      const raw = '[{"amount":-30,"reason":"发红包","category":"发红包","type":"expense","account":"微信"},'
          '{"amount":-10,"category":"红包","type":"expense","account":"微信"},'
          '{"amount":-10,"category":"红包","type":"expense","account":"微信"},'
          '{"amount":-10,"category":"红包","type":"expense","account":"微信"}]';
      final bills = parser.parse(raw);
      expect(bills, hasLength(1));
      expect(bills.single.amount, -30);
      expect(bills.single.type, BillType.expense);
      expect(bills.single.category, '发红包');
    });

    test('没有方向提示时按金额关系判断：他人合计>首项→收入，≤首项→支出', () {
      const othersMore =
          '[{"amount":-5.13,"category":"发红包","type":"expense","account":"微信"},'
          '{"amount":-3,"category":"红包","type":"expense","account":"微信"},'
          '{"amount":-4,"category":"红包","type":"expense","account":"微信"}]';
      final income = parser.parse(othersMore);
      expect(income, hasLength(1));
      expect(income.single.type, BillType.income);
      expect(income.single.amount, 5.13);

      const othersLess =
          '[{"amount":-30,"category":"发红包","type":"expense","account":"微信"},'
          '{"amount":-3,"category":"红包","type":"expense","account":"微信"},'
          '{"amount":-4,"category":"红包","type":"expense","account":"微信"}]';
      final expense = parser.parse(othersLess);
      expect(expense, hasLength(1));
      expect(expense.single.type, BillType.expense);
      expect(expense.single.amount, -30);
    });

    test('不误伤：2 笔 / 备注非空 / 混入非红包分类 / 含收入 / 账户不同 → 原样保留', () {
      expect(
          parser.parse('[{"amount":-5,"category":"红包","type":"expense"},'
              '{"amount":-3,"category":"红包","type":"expense"}]'),
          hasLength(2));
      expect(
          parser.parse('[{"amount":-5,"category":"红包","type":"expense","note":"微信红包"},'
              '{"amount":-3,"category":"红包","type":"expense"},'
              '{"amount":-4,"category":"红包","type":"expense"}]'),
          hasLength(3));
      expect(
          parser.parse('[{"amount":-5,"category":"红包","type":"expense"},'
              '{"amount":-3,"category":"餐饮","type":"expense"},'
              '{"amount":-4,"category":"红包","type":"expense"}]'),
          hasLength(3));
      expect(
          parser.parse('[{"amount":-5,"category":"红包","type":"expense"},'
              '{"amount":4,"category":"红包","type":"income"},'
              '{"amount":-4,"category":"红包","type":"expense"}]'),
          hasLength(3));
      expect(
          parser.parse('[{"amount":-5,"category":"红包","type":"expense","account":"微信"},'
              '{"amount":-3,"category":"红包","type":"expense","account":"支付宝"},'
              '{"amount":-4,"category":"红包","type":"expense","account":"微信"}]'),
          hasLength(3));
    });

    test('收敛后清洗：首项带 discount 也清空，时间为空兜底当前时间', () {
      final bills = parser.parse(
          '[{"amount":-5,"category":"红包","type":"expense","discount":1,"time":"2027-01-01T00:41:00"},'
          '{"amount":-3,"category":"红包","type":"expense","time":"2027-01-01T00:41:00"},'
          '{"amount":-4,"category":"红包","type":"expense","time":"2027-01-01T00:41:00"}]');
      expect(bills, hasLength(1));
      expect(bills.single.discountAmount, isNull);
      expect(bills.single.time, isNotNull);
    });
  });
}
