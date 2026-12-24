import 'package:bulk_sms/core/theme/app_theme.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/widgets/campaign_card.dart';
import 'package:bulk_sms/features/campaigns/widgets/status_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

CampaignHistoryItem _sampleItem({
  CampaignStatus status = CampaignStatus.completed,
  String title = 'Holiday Greeting Campaign',
  String simLabel = 'SIM 1 (Ethio Telecom)',
  int total = 120,
  int ok = 115,
  int fail = 5,
}) {
  return CampaignHistoryItem(
    campaign: Campaign(
      id: 1,
      title: title,
      simMode: SimMode.single,
      simSubscriptionId: 1,
      simLabel: simLabel,
      status: status,
      createdAt: DateTime(2026, 8, 10, 9, 15).millisecondsSinceEpoch,
    ),
    totalCount: total,
    successfulCount: ok,
    unsuccessfulCount: fail,
    pendingCount: 0,
    cancelledCount: 0,
  );
}

void main() {
  group('StatusBadge', () {
    testWidgets(
      'renders required light palette and 1dp border for each status',
      (tester) async {
        final cases =
            <({Widget badge, String label, Color bg, Color fg, Color border})>[
              (
                badge: StatusBadge.fromCampaignStatus(CampaignStatus.running),
                label: 'Running',
                bg: const Color(0xFFE3F2FD),
                fg: const Color(0xFF0D47A1),
                border: const Color(0xFF90CAF9),
              ),
              (
                badge: StatusBadge.fromCampaignStatus(CampaignStatus.paused),
                label: 'Paused',
                bg: const Color(0xFFFFF8E1),
                fg: const Color(0xFF8A4B00),
                border: const Color(0xFFFFD54F),
              ),
              (
                badge: StatusBadge.fromCampaignStatus(CampaignStatus.completed),
                label: 'Completed',
                bg: const Color(0xFFE8F5E9),
                fg: const Color(0xFF1B5E20),
                border: const Color(0xFFA5D6A7),
              ),
              (
                badge: StatusBadge.fromCampaignStatus(CampaignStatus.cancelled),
                label: 'Cancelled',
                bg: const Color(0xFFF5F5F5),
                fg: const Color(0xFF424242),
                border: const Color(0xFFBDBDBD),
              ),
              (
                badge: StatusBadge.fromCampaignStatus(CampaignStatus.draft),
                label: 'Draft',
                bg: const Color(0xFFF5F5F5),
                fg: const Color(0xFF424242),
                border: const Color(0xFFBDBDBD),
              ),
              (
                badge: const StatusBadge(
                  label: 'Failed',
                  tone: StatusBadgeTone.failed,
                ),
                label: 'Failed',
                bg: const Color(0xFFFFEBEE),
                fg: const Color(0xFFB71C1C),
                border: const Color(0xFFEF9A9A),
              ),
            ];

        for (final c in cases) {
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.light,
              home: Scaffold(body: Center(child: c.badge)),
            ),
          );

          final text = tester.widget<Text>(find.text(c.label));
          expect(text.style?.color, c.fg);

          final box = tester.widget<DecoratedBox>(find.byType(DecoratedBox));
          final decoration = box.decoration as BoxDecoration;
          expect(decoration.color, c.bg);
          final border = decoration.border! as Border;
          expect(border.top.color, c.border);
          expect(border.top.width, 1.0);
        }
      },
    );

    testWidgets('uses readable dark variants when theme brightness is dark', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: Scaffold(
            body: Column(
              children: [
                StatusBadge.fromCampaignStatus(CampaignStatus.running),
                StatusBadge.fromCampaignStatus(CampaignStatus.paused),
                StatusBadge.fromCampaignStatus(CampaignStatus.completed),
                StatusBadge.fromCampaignStatus(CampaignStatus.cancelled),
              ],
            ),
          ),
        ),
      );

      final runningColors = StatusBadge.colorsFor(
        StatusBadgeTone.running,
        Brightness.dark,
      );
      final runningText = tester.widget<Text>(find.text('Running'));
      expect(runningText.style?.color, runningColors.foreground);
      expect(runningColors.foreground, isNot(const Color(0xFF0D47A1)));
      expect(runningColors.background.computeLuminance(), lessThan(0.15));
      expect(runningColors.foreground.computeLuminance(), greaterThan(0.45));
    });
  });

  group('CampaignCard', () {
    testWidgets(
      'shows 16dp padding, colored counts, semantic labels, and status per CampaignStatus',
      (tester) async {
        for (final status in CampaignStatus.values) {
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.light,
              home: Scaffold(
                body: CampaignCard(
                  item: _sampleItem(status: status),
                  onTap: () {},
                  onExport: (_) {},
                ),
              ),
            ),
          );
          expect(tester.takeException(), isNull);
          expect(
            find.byType(StatusBadge),
            findsOneWidget,
            reason: 'Expected badge for $status',
          );
        }

        final paddingFinder = find.descendant(
          of: find.byType(CampaignCard),
          matching: find.byWidgetPredicate(
            (w) => w is Padding && w.padding == const EdgeInsets.all(16),
          ),
        );
        expect(paddingFinder, findsOneWidget);

        final countRichText = tester.widget<Text>(
          find.text('Tot 120 · OK 115 · Fail 5'),
        );
        final rootSpan = countRichText.textSpan! as TextSpan;
        final children = rootSpan.children!.cast<TextSpan>();
        expect(children[0].style?.color, const Color(0xFF1565C0));
        expect(children[2].style?.color, const Color(0xFF2E7D32));
        expect(children[4].style?.color, const Color(0xFFC62828));

        expect(
          find.bySemanticsLabel('Total 120, Successful 115, Failed 5'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'does not overflow at 320 dp width and 1.3 text scale with 3-digit counts',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 640),
                textScaler: TextScaler.linear(1.3),
              ),
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 320,
                    child: CampaignCard(
                      item: _sampleItem(
                        status: CampaignStatus.completed,
                        title:
                            'Very Long Ethiopian Holiday Announcement Campaign Title For Testing Ellipsis',
                        simLabel: 'SIM 1 (Ethio Telecom Primary Slot)',
                        total: 999,
                        ok: 888,
                        fail: 111,
                      ),
                      onTap: () {},
                      onExport: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Tot 999 · OK 888 · Fail 111'), findsOneWidget);

        // Verify the counts widget fits inside the card on one line via FittedBox.
        final fittedBox = tester.widget<FittedBox>(
          find.descendant(
            of: find.byType(CampaignCard),
            matching: find.byType(FittedBox),
          ),
        );
        expect(fittedBox.fit, BoxFit.scaleDown);

        final countBox = tester.getRect(
          find.text('Tot 999 · OK 888 · Fail 111'),
        );
        final cardBox = tester.getRect(find.byType(CampaignCard));
        expect(countBox.right, lessThanOrEqualTo(cardBox.right));
        expect(countBox.height, lessThan(36));
      },
    );

    testWidgets(
      'shows Cancel button only for running or paused campaigns without narrow overflow',
      (tester) async {
        for (final status in CampaignStatus.values) {
          var cancelTapped = 0;
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.light,
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(320, 640),
                  textScaler: TextScaler.linear(1.3),
                ),
                child: Scaffold(
                  body: SizedBox(
                    width: 320,
                    child: CampaignCard(
                      item: _sampleItem(
                        status: status,
                        title: 'Long Running Campaign Title',
                      ),
                      onTap: () {},
                      onExport: (_) {},
                      onCancel: () => cancelTapped++,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final expectCancelVisible =
              status == CampaignStatus.running ||
              status == CampaignStatus.paused;
          expect(
            find.widgetWithText(TextButton, 'Cancel'),
            expectCancelVisible ? findsOneWidget : findsNothing,
            reason: 'Unexpected Cancel visibility for $status',
          );
          if (expectCancelVisible) {
            await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
            expect(cancelTapped, 1);
          }
        }
      },
    );
  });
}
