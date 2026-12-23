import 'package:bulk_sms/main.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('App launches to placeholder screen', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const ProviderScope(child: BulkSmsApp()));

    expect(find.text('Bulk SMS'), findsOneWidget);
    expect(find.text('Bulk SMS — Setup Ready'), findsOneWidget);
  });
}
