import 'package:flutter_test/flutter_test.dart';
import 'package:beecount/cloud/sync/entity_serializer.dart';
import 'package:beecount/data/db.dart';

void main() {
  test('serializeLedger 携带 monthStartDay', () {
    final ledger = Ledger(
      id: 1,
      name: '测试',
      currency: 'CNY',
      type: 'personal',
      createdAt: DateTime(2026, 1, 1),
      syncId: 'L1',
      myRole: 'owner',
      memberCount: 1,
      isShared: false,
      ownerUserId: null,
      monthStartDay: 15,
    );
    final m = EntitySerializer.serializeLedger(ledger);
    expect(m['monthStartDay'], 15);
    expect(m['ledgerName'], '测试');
  });

  test('serializeLedger monthStartDay=1 默认值', () {
    final ledger = Ledger(
      id: 2,
      name: '默认账本',
      currency: 'USD',
      type: 'personal',
      createdAt: DateTime(2026, 1, 1),
      syncId: 'L2',
      myRole: 'owner',
      memberCount: 1,
      isShared: false,
      ownerUserId: null,
      monthStartDay: 1,
    );
    final m = EntitySerializer.serializeLedger(ledger);
    expect(m['monthStartDay'], 1);
    expect(m['currency'], 'USD');
    expect(m['syncId'], 'L2');
  });

  test('serializeTransaction 携带报销三态与实收金额', () {
    final tx = Transaction(
      id: 1,
      ledgerId: 1,
      type: 'expense',
      amount: 32,
      happenedAt: DateTime(2026, 6, 1),
      excludeFromStats: false,
      excludeFromBudget: false,
      reimbursementStatus: 2,
      reimbursedAmount: 20,
    );
    final m = EntitySerializer.serializeTransaction(tx);
    expect(m['reimbursementStatus'], 2);
    expect(m['reimbursedAmount'], 20);
  });

  test('serializeBudget 携带 v39 高级字段', () {
    final budget = Budget(
      id: 1,
      ledgerId: 1,
      type: 'category',
      amount: 500,
      period: 'monthly',
      startDay: 1,
      enabled: true,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      name: '餐饮预算',
      startMonth: '2026-06',
      endMonth: '2026-06',
      statType: 'expense',
      minAmount: 1,
      maxAmount: 999,
      categoryIds: '3,4',
      carryOver: false,
    );
    final m = EntitySerializer.serializeBudget(budget);
    expect(m['name'], '餐饮预算');
    expect(m['startMonth'], '2026-06');
    expect(m['endMonth'], '2026-06');
    expect(m['statType'], 'expense');
    expect(m['minAmount'], 1);
    expect(m['maxAmount'], 999);
    expect(m['categoryIds'], '3,4');
    expect(m['carryOver'], false);
  });
}
