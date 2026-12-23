import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/widgets/confirm_dialog.dart';
import 'package:bulk_sms/core/widgets/empty_state_view.dart';
import 'package:bulk_sms/core/widgets/error_state_view.dart';
import 'package:bulk_sms/core/widgets/loading_view.dart';
import 'package:bulk_sms/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('AppShell renders 3 tabs and switches placeholder views', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const ProviderScope(child: BulkSmsApp()));

    expect(find.byType(NavigationDestination), findsNWidgets(3));
    expect(find.text('Contacts'), findsWidgets);
    expect(
      find.text('Contact import and management will appear here.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Campaigns').last);
    await tester.pumpAndSettle();
    expect(
      find.text('Campaign history and delivery reports will appear here.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    expect(
      find.text('Sending preferences and permissions will appear here.'),
      findsOneWidget,
    );
  });

  testWidgets('Shared state widgets render expected content and callbacks', (
    WidgetTester tester,
  ) async {
    var actionCalled = false;
    var retryCalled = false;

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: LoadingView(message: 'Loading data...')),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Loading data...'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EmptyStateView(
            icon: Icons.inbox,
            title: 'Nothing here',
            subtitle: 'Import items to continue',
            actionLabel: 'Import',
            onAction: () => actionCalled = true,
          ),
        ),
      ),
    );
    expect(find.text('Nothing here'), findsOneWidget);
    await tester.tap(find.text('Import'));
    expect(actionCalled, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ErrorStateView(
            error: const AppDatabaseException('Disk full', code: 'DB_01'),
            onRetry: () => retryCalled = true,
          ),
        ),
      ),
    );
    expect(find.text('Disk full'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    expect(retryCalled, isTrue);
  });

  testWidgets('ConfirmDialog supports standard and typed confirmation', (
    WidgetTester tester,
  ) async {
    bool? standardResult;
    bool? typedResult;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                ElevatedButton(
                  onPressed: () async {
                    standardResult = await showConfirmDialog(
                      context,
                      title: 'Delete batch',
                      message: 'Archive contacts?',
                    );
                  },
                  child: const Text('Open Standard'),
                ),
                ElevatedButton(
                  onPressed: () async {
                    typedResult = await showConfirmDialog(
                      context,
                      title: 'Clear data',
                      message: 'This clears local history.',
                      confirmLabel: 'Clear',
                      isDestructive: true,
                      requiredConfirmationText: 'CLEAR',
                    );
                  },
                  child: const Text('Open Typed'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Standard'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(standardResult, isTrue);

    await tester.tap(find.text('Open Typed'));
    await tester.pumpAndSettle();

    final confirmButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Clear'),
    );
    expect(confirmButton.onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'CLEAR');
    await tester.pump();

    final enabledButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Clear'),
    );
    expect(enabledButton.onPressed, isNotNull);

    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(typedResult, isTrue);
  });
}
