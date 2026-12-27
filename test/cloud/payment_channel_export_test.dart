/// v46 导入导出回环：导出带 paymentChannel（version 8）；v7 旧文件缺字段
/// 导入为 null；v8 导出再导入渠道不丢。
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:beecount/cloud/transactions_json.dart';
import 'package:beecount/data/db.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BeeDatabase db;
  late LocalRepository repo;
  late int ledgerId;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = BeeDatabase.forTesting(NativeDatabase.memory());
    repo = LocalRepository(db);
    ledgerId = await repo.createLedger(name: '支付链路导出', currency: 'CNY');
    await repo.createCategory(name: '餐饮', kind: 'expense');
    final accId = await repo.createAccount(
        ledgerId: ledgerId, name: '招行信用卡', type: 'credit_card');
    await repo.addTransaction(
      ledgerId: ledgerId,
      type: 'expense',
      amount: 36.5,
      categoryId: (await repo.getUsableCategories('expense')).first.id,
      accountId: accId,
      happenedAt: DateTime(2026, 12, 27, 12, 30),
      note: '午餐',
      paymentChannel: 'wechat',
    );
    await repo.addTransaction(
      ledgerId: ledgerId,
      type: 'expense',
      amount: 8,
      categoryId: (await repo.getUsableCategories('expense')).first.id,
      accountId: accId,
      happenedAt: DateTime(2026, 12, 27, 13, 0),
      note: '旧数据无渠道',
    );
  });

  tearDown(() async => db.close());

  test('导出 version 8，带渠道的交易写 paymentChannel，旧数据无该键', () async {
    final json = await exportTransactionsJson(db, ledgerId);
    final map = jsonDecode(json) as Map<String, dynamic>;
    expect(map['version'], 8);
    final items = (map['items'] as List).cast<Map<String, dynamic>>();
    final withChannel = items.firstWhere((it) => it['note'] == '午餐');
    expect(withChannel['paymentChannel'], 'wechat');
    final legacy = items.firstWhere((it) => it['note'] == '旧数据无渠道');
    expect(legacy.containsKey('paymentChannel'), isFalse);
  });

  test('v8 导出 → 解析：渠道回稳定 key；v7 旧文件缺字段 → null', () async {
    final json = await exportTransactionsJson(db, ledgerId);
    final parsed = parseJsonToImportData(json);
    expect(
      parsed.transactions
          .firstWhere((t) => t.note == '午餐')
          .paymentChannel,
      'wechat',
    );
    expect(
      parsed.transactions
          .firstWhere((t) => t.note == '旧数据无渠道')
          .paymentChannel,
      isNull,
    );

    // 模拟 v7 旧文件：降版本 + 去掉 paymentChannel 键
    final map = jsonDecode(json) as Map<String, dynamic>;
    map['version'] = 7;
    for (final it in (map['items'] as List).cast<Map<String, dynamic>>()) {
      it.remove('paymentChannel');
    }
    final legacy = parseJsonToImportData(jsonEncode(map));
    expect(legacy.transactions.every((t) => t.paymentChannel == null), isTrue);
  });

  test('v8 导出再导入新账本：渠道不丢', () async {
    final json = await exportTransactionsJson(db, ledgerId);
    final targetLedger = await repo.createLedger(name: '导入目标', currency: 'CNY');
    await importTransactionsJson(repo, targetLedger, json);
    final txs = await repo.getTransactionsByLedger(targetLedger);
    final imported = txs.firstWhere((t) => t.note == '午餐');
    expect(imported.paymentChannel, 'wechat');
    final legacy = txs.firstWhere((t) => t.note == '旧数据无渠道');
    expect(legacy.paymentChannel, isNull);
  });
}
