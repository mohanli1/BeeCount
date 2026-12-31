import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/pages/shared/transactions/transaction_list_item.dart';
import 'package:beecount/utils/slip_delete_message.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pumpRow(WidgetTester tester,
      {required List<String> calls, String? title, String? message}) async {
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
          body: TransactionListItem(
        icon: Icons.receipt_long,
        title: '报销收款',
        amount: 60,
        isExpense: false,
        hide: false,
        onDelete: () => calls.add('deleted'),
        deleteConfirmTitle: title,
        deleteConfirmMessage: message,
      )),
    )));
    await tester.pumpAndSettle();
  }

  testWidgets('报销单流水的删除确认框提示会连带删掉整张报销单', (tester) async {
    final calls = <String>[];
    await pumpRow(tester,
        calls: calls,
        title: slipDeleteConfirmTitle,
        message: slipDeleteConfirmMessage);

    await tester.drag(
        find.byKey(const ValueKey('transaction-swipe')), const Offset(-120, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('transaction-swipe-delete')));
    await tester.pumpAndSettle();

    expect(find.text(slipDeleteConfirmTitle), findsOneWidget);
    expect(find.text(slipDeleteConfirmMessage), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(calls, ['deleted']);
  });

  testWidgets('普通流水保持通用删除确认文案', (tester) async {
    final calls = <String>[];
    await pumpRow(tester, calls: calls);

    await tester.drag(
        find.byKey(const ValueKey('transaction-swipe')), const Offset(-120, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('transaction-swipe-delete')));
    await tester.pumpAndSettle();

    final l = AppLocalizations.of(tester.element(find.byType(Scaffold)));
    expect(find.text(l.deleteConfirmTitle), findsOneWidget);
    expect(find.text(l.deleteConfirmMessage), findsOneWidget);
    expect(find.text(slipDeleteConfirmTitle), findsNothing);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
  });
}
