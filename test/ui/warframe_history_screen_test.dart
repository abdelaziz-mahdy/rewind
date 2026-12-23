import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rewind/src/events/warframe/warframe_history_reader.dart';
import 'package:rewind/src/ui/theme.dart';
import 'package:rewind/src/ui/warframe_history_screen.dart';

void main() {
  Future<void> show(
      WidgetTester t, List<WarframeSessionRecord> sessions) async {
    await t.pumpWidget(MaterialApp(
      theme: rewindTheme(),
      home: WarframeHistoryScreen(load: () async => sessions),
    ));
    await t.pump();
  }

  testWidgets('lists missions, the player\'s own rewards and trades',
      (t) async {
    final start = DateTime.now().subtract(const Duration(hours: 3));
    await show(t, [
      WarframeSessionRecord(
        startedAt: start,
        endedAt: start.add(const Duration(minutes: 64, seconds: 5)),
        missions: const [
          WarframeMissionRecord(
            title: 'Lith (Earth)',
            type: 'Defense',
            faction: 'Grineer',
            result: 'succeeded',
            duration: Duration(minutes: 12, seconds: 25),
          ),
          WarframeMissionRecord(title: 'Mot (Void)', result: 'failed'),
        ],
        rewards: const [
          WarframeRewardRecord(item: 'Orokin Cell', accountId: 'a', mine: true),
          WarframeRewardRecord(item: 'Not Mine', accountId: 'b', mine: false),
          WarframeRewardRecord(item: 'Unknown', accountId: 'c'),
        ],
        trades: const [
          WarframeTradeRecord(
              partner: 'Tenno', offered: ['Ash Prime'], received: ['50 Plat']),
        ],
      ),
    ]);

    expect(find.text('3 h ago'), findsOneWidget);
    expect(find.text('1:04:05'), findsOneWidget);
    expect(find.text('Lith (Earth)'), findsOneWidget);
    expect(find.text('Defense · Grineer'), findsOneWidget);
    expect(find.text('Completed'), findsOneWidget);
    expect(find.text('12:25'), findsOneWidget);
    expect(find.text('Failed'), findsOneWidget);
    expect(find.text('0:00'), findsNothing, reason: 'unknown is not zero');
    expect(find.text('Orokin Cell'), findsOneWidget);
    expect(find.text('Not Mine'), findsNothing);
    expect(find.text('Unknown'), findsNothing);
    expect(find.text('Trade with Tenno'), findsOneWidget);
    expect(find.text('Gave Ash Prime · Got 50 Plat'), findsOneWidget);
  });

  testWidgets('says so when there is nothing yet', (t) async {
    await show(t, const []);
    expect(find.textContaining('No missions yet'), findsOneWidget);
  });
}
