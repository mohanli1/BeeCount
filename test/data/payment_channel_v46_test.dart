// v46 支付链路：渠道稳定 key 归一化 + `transactions.payment_channel` 读写/清空
// + 旧表加列后数据完整且新列为 NULL。
import 'package:beecount/data/db.dart';
import 'package:beecount/data/payment_channels.dart';
import 'package:beecount/data/repositories/local/local_repository.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PaymentChannels', () {
    test('normalize: 渠道名/别名/key → 稳定 key，未知/占位词返回 null', () {
      expect(PaymentChannels.normalize('微信支付'), 'wechat');
      expect(PaymentChannels.normalize('微信'), 'wechat');
      expect(PaymentChannels.normalize('WeChat Pay'), 'wechat');
      expect(PaymentChannels.normalize('wechat'), 'wechat');
      expect(PaymentChannels.normalize('支付宝'), 'alipay');
      expect(PaymentChannels.normalize('Alipay'), 'alipay');
      expect(PaymentChannels.normalize('云闪付'), 'unionpay');
      expect(PaymentChannels.normalize('UnionPay'), 'unionpay');
      expect(PaymentChannels.normalize('美团支付'), 'meituan');
      expect(PaymentChannels.normalize('美团'), 'meituan');
      expect(PaymentChannels.normalize('京东支付'), 'jd');
      expect(PaymentChannels.normalize('京东'), 'jd');
      expect(PaymentChannels.normalize('其他'), 'other');
      expect(PaymentChannels.normalize('未知'), isNull);
      expect(PaymentChannels.normalize('无'), isNull);
      expect(PaymentChannels.normalize('不记录'), isNull);
      expect(PaymentChannels.normalize('未知渠道'), isNull);
      expect(PaymentChannels.normalize(''), isNull);
      expect(PaymentChannels.normalize(null), isNull);
      expect(PaymentChannels.normalize('银行卡'), isNull);
    });

    test('来源包名映射：5 个已知包 → 渠道；系统/桌面/相册/未知 → null', () {
      expect(PaymentChannels.channelFromSourcePackage('com.tencent.mm'), 'wechat');
      expect(PaymentChannels.channelFromSourcePackage('com.eg.android.AlipayGphone'), 'alipay');
      expect(PaymentChannels.channelFromSourcePackage('com.unionpay'), 'unionpay');
      expect(PaymentChannels.channelFromSourcePackage('com.sankuai.meituan'), 'meituan');
      expect(PaymentChannels.channelFromSourcePackage('com.jingdong.app.mall'), 'jd');
      expect(PaymentChannels.channelFromSourcePackage('com.android.systemui'), isNull);
      expect(PaymentChannels.channelFromSourcePackage('com.miui.home'), isNull);
      expect(PaymentChannels.channelFromSourcePackage('com.android.gallery3d'), isNull);
      expect(PaymentChannels.channelFromSourcePackage('com.other.app'), isNull);
      expect(PaymentChannels.channelFromSourcePackage(''), isNull);
      expect(PaymentChannels.channelFromSourcePackage(null), isNull);
    });

    test('钱包账户名反推渠道', () {
      expect(PaymentChannels.fromWalletAccountName('微信零钱'), 'wechat');
      expect(PaymentChannels.fromWalletAccountName('微信'), 'wechat');
      expect(PaymentChannels.fromWalletAccountName('支付宝'), 'alipay');
      expect(PaymentChannels.fromWalletAccountName('余额宝'), 'alipay');
      expect(PaymentChannels.fromWalletAccountName('花呗'), 'alipay');
      expect(PaymentChannels.fromWalletAccountName('京东白条'), 'jd');
      expect(PaymentChannels.fromWalletAccountName('白条'), 'jd');
      expect(PaymentChannels.fromWalletAccountName('微信分付'), 'wechat');
      expect(PaymentChannels.fromWalletAccountName('分付'), 'wechat');
      expect(PaymentChannels.fromWalletAccountName('美团月付'), 'meituan');
      expect(PaymentChannels.fromWalletAccountName('抖音月付'), isNull);
      expect(PaymentChannels.fromWalletAccountName('借呗'), isNull);
      expect(PaymentChannels.fromWalletAccountName('云闪付'), 'unionpay');
      expect(PaymentChannels.fromWalletAccountName('招商银行信用卡(1234)'), isNull);
      expect(PaymentChannels.fromWalletAccountName(''), isNull);
      expect(PaymentChannels.fromWalletAccountName(null), isNull);
    });
  });

  group('transactions.payment_channel (v46)', () {
    late BeeDatabase db;
    late LocalRepository repo;
    late int ledgerId;
    late int accountId;

    setUp(() async {
      db = BeeDatabase.forTesting(NativeDatabase.memory());
      repo = LocalRepository(db);
      ledgerId = await db.into(db.ledgers).insert(LedgersCompanion.insert(
          name: '支付链路测试', currency: const Value('CNY')));
      accountId = await db.into(db.accounts).insert(AccountsCompanion.insert(
          ledgerId: ledgerId, name: '招商银行信用卡(1234)'));
    });

    tearDown(() async => db.close());

    test('新列可空：不传渠道为 NULL；传渠道存稳定 key；accountId 语义不变', () async {
      final legacyId = await repo.addTransaction(
        ledgerId: ledgerId,
        type: 'expense',
        amount: 12.5,
        happenedAt: DateTime(2026, 12, 1, 9),
      );
      final legacy = await repo.getTransactionById(legacyId);
      expect(legacy!.paymentChannel, isNull);

      final id = await repo.addTransaction(
        ledgerId: ledgerId,
        type: 'expense',
        amount: 30,
        accountId: accountId,
        happenedAt: DateTime(2026, 12, 1, 10),
        paymentChannel: 'wechat',
      );
      final tx = await repo.getTransactionById(id);
      expect(tx!.paymentChannel, 'wechat');
      expect(tx.accountId, accountId); // 资金账户仍是实际扣款账户
    });

    test('updateTransaction：不传保持不变 / 传值写入 / clearPaymentChannel 清空', () async {
      final id = await repo.addTransaction(
        ledgerId: ledgerId,
        type: 'expense',
        amount: 30,
        accountId: accountId,
        happenedAt: DateTime(2026, 12, 1, 10),
        paymentChannel: 'wechat',
      );
      expect((await repo.getTransactionById(id))!.paymentChannel, 'wechat');

      // 其他编辑入口不传渠道 → 不改动
      await repo.updateTransaction(
          id: id, type: 'expense', amount: 31, note: '改金额');
      expect((await repo.getTransactionById(id))!.paymentChannel, 'wechat');

      // 显式改渠道
      await repo.updateTransaction(
          id: id, type: 'expense', amount: 31, paymentChannel: 'alipay');
      expect((await repo.getTransactionById(id))!.paymentChannel, 'alipay');

      // 显式清空（编辑页选「不记录」）
      await repo.updateTransaction(
          id: id, type: 'expense', amount: 31, clearPaymentChannel: true);
      expect((await repo.getTransactionById(id))!.paymentChannel, isNull);
    });

    test('v45 旧表执行 v46 迁移 SQL：旧数据完整、新列为 NULL', () async {
      await db.customStatement('''
        CREATE TABLE legacy_tx (
          id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
          ledger_id INTEGER NOT NULL,
          type TEXT NOT NULL,
          amount REAL NOT NULL,
          account_id INTEGER,
          note TEXT,
          happened_at INTEGER NOT NULL DEFAULT 0
        )''');
      await db.customStatement(
          "INSERT INTO legacy_tx (id, ledger_id, type, amount, account_id, note) "
          "VALUES (1, 1, 'expense', 25.5, 7, '旧数据')");
      // 与 db.dart `if (from < 46)` 块内 SQL 一字不差。
      await db.customStatement(
          'ALTER TABLE legacy_tx ADD COLUMN payment_channel TEXT;');

      final rows = await db
          .customSelect(
              'SELECT id, amount, account_id, note, payment_channel FROM legacy_tx')
          .get();
      expect(rows.length, 1);
      final r = rows.first;
      expect(r.read<double>('amount'), 25.5);
      expect(r.read<int?>('account_id'), 7);
      expect(r.readNullable<String>('note'), '旧数据');
      expect(r.readNullable<String>('payment_channel'), isNull);

      // 回填 SQL 之外：迁移后新数据可写
      await db.customStatement(
          "UPDATE legacy_tx SET payment_channel = 'unionpay' WHERE id = 1");
      final after = await db
          .customSelect('SELECT payment_channel FROM legacy_tx WHERE id = 1')
          .getSingle();
      expect(after.read<String>('payment_channel'), 'unionpay');
    });
  });
}
