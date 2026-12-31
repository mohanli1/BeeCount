/// v46 支付链路：BillInfo channel 解析、Prompt 来源提示、BillCreationService
/// 渠道归一化与「具体付款方式 > 渠道钱包 > 默认账户」优先级。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:beecount/ai/core/ai_extraction_context.dart';
import 'package:beecount/ai/core/bill_info.dart';
import 'package:beecount/ai/core/prompt_builder.dart';
import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:beecount/services/billing/bill_creation_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BillInfo.paymentChannel', () {
    test('解析 AI JSON channel 为稳定 key（中文/英文/key 均可）', () {
      BillInfo parse(String ch) =>
          BillInfo.fromJson({'amount': -10, 'type': 'expense', 'channel': ch});
      expect(parse('微信支付').paymentChannel, 'wechat');
      expect(parse('支付宝').paymentChannel, 'alipay');
      expect(parse('云闪付').paymentChannel, 'unionpay');
      expect(parse('美团支付').paymentChannel, 'meituan');
      expect(parse('京东支付').paymentChannel, 'jd');
      expect(parse('微信').paymentChannel, 'wechat');
      expect(parse('未知').paymentChannel, isNull);
      expect(parse('').paymentChannel, isNull);
    });

    test('toJson 同时输出 paymentChannel 与 channel；缺 channel → null', () {
      final b = BillInfo.fromJson({'amount': -10, 'channel': '支付宝'});
      expect(b.toJson()['paymentChannel'], 'alipay');
      expect(b.toJson()['channel'], 'alipay');
      final none = BillInfo.fromJson({'amount': -10});
      expect(none.paymentChannel, isNull);
    });
  });

  group('PromptBuilder 来源提示', () {
    const builder = PromptBuilder();

    test('无来源提示时占位符替换为空，旧 prompt 语义不变', () {
      final out = builder.build(
        context: AiExtractionContext.fallback,
        inputSource: 'X',
        now: DateTime(2026, 5, 26),
      );
      expect(out.contains('{{SOURCE_PLATFORM_HINT}}'), isFalse);
      expect(out.contains('来源 App：'), isFalse);
      expect(out, contains('11. channel:'));
    });

    test('有 sourcePackage（微信）时注入来源 App 提示；未知包名不注入', () {
      final wechat = builder.build(
        context: const AiExtractionContext(
            sourcePackage: 'com.tencent.mm', sourceChannelHint: 'wechat'),
        inputSource: 'X',
        now: DateTime(2026, 5, 26),
      );
      expect(wechat, contains('来源 App：微信支付'));
      expect(wechat, contains('com.tencent.mm'));
      expect(wechat, contains('channel 填「微信支付」'));

      final unknown = builder.build(
        context: const AiExtractionContext(sourcePackage: 'com.android.systemui'),
        inputSource: 'X',
        now: DateTime(2026, 5, 26),
      );
      expect(unknown.contains('来源 App：'), isFalse);
    });

    test('占位符登记表与默认模板双向一致（新增占位符已登记）', () {
      expect(PromptBuilder.placeholdersMatchDefaultTemplate, isTrue);
    });

    test('默认模板含 channel 字段与 4 条渠道示例', () {
      expect(PromptBuilder.defaultTemplate, contains('微信支付 付款方式: 招商银行信用卡(1234)'));
      expect(PromptBuilder.defaultTemplate, contains('"channel":"微信支付"'));
      expect(PromptBuilder.defaultTemplate, contains('"channel":"支付宝"'));
      expect(PromptBuilder.defaultTemplate, contains('"channel":"美团支付"'));
      expect(PromptBuilder.defaultTemplate, contains('"channel":"云闪付"'));
      expect(PromptBuilder.defaultTemplate, contains('5. 渠道单独填 channel'));
    });
  });

  group('BillCreationService 渠道与账户匹配', () {
    late BeeDatabase db;
    late LocalRepository repo;
    late BillCreationService service;
    late int ledgerId;
    late int cmbId;
    late int wechatId;
    late int alipayId;
    late int huabeiId;
    late int yuebaoId;
    late int ccbId;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = BeeDatabase.forTesting(NativeDatabase.memory());
      repo = LocalRepository(db);
      service = BillCreationService(repo);
      ledgerId = await repo.createLedger(name: '支付链路', currency: 'CNY');
      await repo.createCategory(name: '餐饮', kind: 'expense');
      await repo.createCategory(name: '转账', kind: 'expense');
      cmbId = await repo.createAccount(ledgerId: ledgerId, name: '招行信用卡', type: 'credit_card');
      wechatId = await repo.createAccount(ledgerId: ledgerId, name: '微信零钱', type: 'cash');
      alipayId = await repo.createAccount(ledgerId: ledgerId, name: '支付宝', type: 'cash');
      huabeiId = await repo.createAccount(ledgerId: ledgerId, name: '花呗', type: 'credit_card');
      yuebaoId = await repo.createAccount(ledgerId: ledgerId, name: '余额宝', type: 'cash');
      ccbId = await repo.createAccount(ledgerId: ledgerId, name: '建行', type: 'debit_card');
    });

    tearDown(() async => db.close());

    Future<Transaction> save(BillInfo bill) async {
      final id = await service.createFromBill(bill: bill, ledgerId: ledgerId);
      expect(id, isNotNull);
      return (await repo.getTransactionById(id!))!;
    }

    BillInfo bill({
      required String? account,
      String? channel,
      BillType type = BillType.expense,
    }) =>
        BillInfo(
          amount: -30,
          time: DateTime(2026, 12, 27, 12),
          category: '餐饮',
          type: type,
          account: account,
          paymentChannel: channel,
        );

    test('微信 → 招行信用卡：渠道 wechat，账户仍为招行信用卡', () async {
      final tx = await save(bill(account: '招行信用卡', channel: '微信支付'));
      expect(tx.paymentChannel, 'wechat');
      expect(tx.accountId, cmbId);
    });

    test('微信 → 零钱：账户微信零钱，渠道 wechat', () async {
      final tx = await save(bill(account: '微信零钱', channel: '微信支付'));
      expect(tx.paymentChannel, 'wechat');
      expect(tx.accountId, wechatId);
    });

    test('支付宝 → 花呗 / 余额宝', () async {
      final hb = await save(bill(account: '花呗', channel: '支付宝'));
      expect(hb.paymentChannel, 'alipay');
      expect(hb.accountId, huabeiId);
      final yb = await save(bill(account: '余额宝', channel: '支付宝'));
      expect(yb.paymentChannel, 'alipay');
      expect(yb.accountId, yuebaoId);
    });

    test('云闪付 → 招行信用卡；美团 → 建行卡', () async {
      final up = await save(bill(account: '招行信用卡', channel: '云闪付'));
      expect(up.paymentChannel, 'unionpay');
      expect(up.accountId, cmbId);
      final mt = await save(bill(account: '建行', channel: '美团支付'));
      expect(mt.paymentChannel, 'meituan');
      expect(mt.accountId, ccbId);
    });

    test('只有渠道没有付款方式：微信→落微信钱包账户；支付宝→落支付宝账户', () async {
      final wx = await save(bill(account: null, channel: '微信支付'));
      expect(wx.paymentChannel, 'wechat');
      expect(wx.accountId, wechatId);
      final ali = await save(bill(account: null, channel: '支付宝'));
      expect(ali.paymentChannel, 'alipay');
      expect(ali.accountId, alipayId);
    });

    test('只有渠道但无对应钱包账户：渠道仍保存，账户不猜银行卡（落默认/空）', () async {
      // 不设默认账户 → accountId 为空
      final tx = await save(bill(account: null, channel: '美团支付'));
      expect(tx.paymentChannel, 'meituan');
      expect(tx.accountId, isNull);
      // 银行账户一个都没被选中
      expect(tx.accountId, isNot(cmbId));
      expect(tx.accountId, isNot(ccbId));
    });

    test('只有付款方式没有渠道：渠道为 null，账户照常匹配', () async {
      final tx = await save(bill(account: '招行信用卡', channel: null));
      expect(tx.paymentChannel, isNull);
      expect(tx.accountId, cmbId);
    });

    test('两者都没有：渠道 null，账户走默认（无默认则空）', () async {
      final tx = await save(bill(account: null, channel: null));
      expect(tx.paymentChannel, isNull);
      expect(tx.accountId, isNull);
    });

    test('AI 给的付款方式匹配不到时：保留渠道、账户留空（不落渠道钱包/默认账户）', () async {
      SharedPreferences.setMockInitialValues({
        'account_feature_enabled': true,
        'default_expense_account_id': cmbId,
      });
      final tx = await save(bill(account: '不存在的银行卡', channel: '微信支付'));
      expect(tx.paymentChannel, 'wechat');
      expect(tx.accountId, isNull); // 具体付款方式匹配不到 → 留空等补选
      expect(tx.accountId, isNot(wechatId)); // 不落渠道钱包
      expect(tx.accountId, isNot(cmbId)); // 不落默认账户
    });

    test('信用卡尾号/银行简称可命中：招商银行信用卡(1234) → 招行信用卡', () async {
      final tx = await save(bill(account: '招商银行信用卡(1234)', channel: '微信支付'));
      expect(tx.paymentChannel, 'wechat');
      expect(tx.accountId, cmbId);
    });

    test('尾号辅助匹配：account.cardLastFour 与 AI 给的 (1234) 一致 → 唯一命中', () async {
      final cardId = await repo.createAccount(
          ledgerId: ledgerId,
          name: '招行卡A',
          type: 'credit_card',
          cardLastFour: '8899');
      final tx = await save(bill(account: '招商银行信用卡(8899)', channel: '支付宝'));
      expect(tx.paymentChannel, 'alipay');
      expect(tx.accountId, cardId);
      expect(tx.accountId, isNot(huabeiId));
    });

    test('白条等无映射的具体付款方式匹配不到 → 留空，不落默认账户', () async {
      SharedPreferences.setMockInitialValues({
        'account_feature_enabled': true,
        'default_expense_account_id': cmbId,
      });
      final tx = await save(bill(account: '白条', channel: '京东支付'));
      expect(tx.paymentChannel, 'jd');
      expect(tx.accountId, isNull);
    });

    test('转账不写渠道（即使 AI 给了渠道）', () async {
      final tx = await save(BillInfo(
        amount: 100,
        time: DateTime(2026, 12, 27, 12),
        category: '转账',
        type: BillType.transfer,
        account: '招行信用卡',
        toAccount: '建行',
        paymentChannel: '微信支付',
      ));
      expect(tx.type, 'transfer');
      expect(tx.paymentChannel, isNull);
    });

    test('非法/占位渠道不落库', () async {
      final tx = await save(bill(account: '招行信用卡', channel: '未知'));
      expect(tx.paymentChannel, isNull);
    });
  });

  group('无渠道钱包账户时的兜底（泛渠道名 vs 具体付款方式）', () {
    late BeeDatabase db;
    late LocalRepository repo;
    late BillCreationService service;
    late int ledgerId;
    late int debitId;

    setUp(() async {
      SharedPreferences.setMockInitialValues({'account_feature_enabled': true});
      db = BeeDatabase.forTesting(NativeDatabase.memory());
      repo = LocalRepository(db);
      service = BillCreationService(repo);
      ledgerId = await repo.createLedger(name: '无钱包', currency: 'CNY');
      await repo.createCategory(name: '餐饮', kind: 'expense');
      await repo.createAccount(ledgerId: ledgerId, name: '招行信用卡', type: 'credit_card');
      debitId = await repo.createAccount(ledgerId: ledgerId, name: '建行', type: 'debit_card');
      SharedPreferences.setMockInitialValues({
        'account_feature_enabled': true,
        'default_expense_account_id': debitId,
      });
    });

    tearDown(() async => db.close());

    Future<Transaction> save(String? account, String? channel) async {
      final id = await service.createFromBill(
          ledgerId: ledgerId,
          bill: BillInfo(
            amount: -30,
            time: DateTime(2026, 12, 27, 12),
            category: '餐饮',
            type: BillType.expense,
            account: account,
            paymentChannel: channel,
          ));
      return (await repo.getTransactionById(id!))!;
    }

    test('泛渠道名（支付宝）无对应钱包 → 走默认账户', () async {
      final tx = await save('支付宝', '支付宝');
      expect(tx.paymentChannel, 'alipay');
      expect(tx.accountId, debitId);
    });

    test('具体付款方式（交通银行信用卡(1234)）匹配不到 → 留空，不落默认账户', () async {
      final tx = await save('交通银行信用卡(1234)', '微信支付');
      expect(tx.paymentChannel, 'wechat');
      expect(tx.accountId, isNull);
      expect(tx.accountId, isNot(debitId));
    });

    test('未给账户 → 渠道无钱包可落时走默认账户', () async {
      final tx = await save(null, '微信支付');
      expect(tx.paymentChannel, 'wechat');
      expect(tx.accountId, debitId);
    });
  });
}
