import 'package:material_ui/material_ui.dart';

import '../events/warframe/warframe_history_reader.dart';
import 'format_duration.dart';
import 'theme.dart';
import 'widgets/clip_tile.dart' show relativeAge;

/// Route name of [WarframeHistoryScreen], for navigation assertions.
const warframeHistoryRouteName = 'warframe-history';

/// Every Warframe session Rewind has read from the game's log: missions, the
/// player's own relic rewards and accepted trades, newest first.
class WarframeHistoryScreen extends StatefulWidget {
  final Future<List<WarframeSessionRecord>> Function() load;

  const WarframeHistoryScreen({required this.load, super.key});

  @override
  State<WarframeHistoryScreen> createState() => _WarframeHistoryScreenState();
}

class _WarframeHistoryScreenState extends State<WarframeHistoryScreen> {
  late final Future<List<WarframeSessionRecord>> _sessions = widget.load();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Mission history')),
      body: FutureBuilder(
        future: _sessions,
        builder: (context, snapshot) {
          final sessions = snapshot.data;
          if (sessions == null) return const SizedBox.shrink();
          if (sessions.isEmpty) {
            return Center(
              child: Text(
                'No missions yet. They appear here after you play Warframe.',
                style: Theme.of(context).textTheme.bodyMuted,
              ),
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            itemCount: sessions.length,
            itemBuilder: (context, i) => Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints:
                    const BoxConstraints(maxWidth: settingsMaxContentWidth),
                child: _Session(sessions[i]),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Session extends StatelessWidget {
  final WarframeSessionRecord session;

  const _Session(this.session);

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final ended = session.endedAt;
    final mine = session.rewards.where((r) => r.mine == true);
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(_day(session.startedAt), style: text.title),
              ),
              if (ended != null)
                Text(
                  formatDuration(ended.difference(session.startedAt)),
                  semanticsLabel: 'Session length',
                  style: text.numeral
                      .copyWith(color: context.rewindTokens.textMuted),
                ),
            ],
          ),
          const SizedBox(height: 4),
          for (final m in session.missions)
            _Row(
              title: m.title,
              detail: [m.type, m.faction].nonNulls.join(' · '),
              outcome: switch (m.result) {
                'succeeded' => 'Completed',
                'failed' => 'Failed',
                'aborted' => 'Left early',
                _ => null,
              },
              failed: m.result == 'failed',
              duration: m.duration,
            ),
          for (final r in mine) _Row(title: r.item, detail: 'Relic reward'),
          for (final t in session.trades)
            _Row(
              title: t.partner == null ? 'Trade' : 'Trade with ${t.partner}',
              detail: [
                if (t.offered.isNotEmpty) 'Gave ${t.offered.join(', ')}',
                if (t.received.isNotEmpty) 'Got ${t.received.join(', ')}',
              ].join(' · '),
            ),
        ],
      ),
    );
  }

  static String _day(DateTime t) {
    final age = relativeAge(t);
    return age[0].toUpperCase() + age.substring(1);
  }
}

class _Row extends StatelessWidget {
  final String title;
  final String detail;
  final String? outcome;
  final bool failed;
  final Duration duration;

  const _Row({
    required this.title,
    required this.detail,
    this.outcome,
    this.failed = false,
    this.duration = Duration.zero,
  });

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final tokens = context.rewindTokens;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(border: Border(top: hairlineBorder())),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: text.body),
                if (detail.isNotEmpty) Text(detail, style: text.bodyMuted),
              ],
            ),
          ),
          if (outcome != null) ...[
            const SizedBox(width: 12),
            Text(
              outcome!,
              style:
                  text.bodyMuted.copyWith(color: failed ? tokens.danger : null),
            ),
          ],
          SizedBox(
            width: 72,
            // Some missions are logged only when they end, so their length is
            // unknown rather than zero.
            child: duration.inSeconds < 1
                ? null
                : Text(
                    formatDuration(duration),
                    textAlign: TextAlign.end,
                    style: text.numeral.copyWith(color: tokens.textMuted),
                  ),
          ),
        ],
      ),
    );
  }
}
