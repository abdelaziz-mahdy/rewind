// Rebuilds Warframe session history from Rewind's raw EE.log backups.
//
//   dart run tools/warframe_reparse.dart <warframe dir> [accountId]
//
// <warframe dir> is `<recordings folder>/.warframe` (macOS default:
// ~/Movies/Rewind/.warframe). Rewrites every history/<stem>.json from
// raw/EE-<stem>.log[.gz], resolving node names from the cached
// solNodes.json when present (no network). Quit Rewind first, or it may
// rewrite the live session's file behind you.
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:rewind/src/events/warframe/sol_nodes.dart';
import 'package:rewind/src/events/warframe/warframe_history_store.dart';
import 'package:rewind/src/events/warframe/warframe_reparse.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln(
        'usage: dart run tools/warframe_reparse.dart <warframe dir> [accountId]');
    exit(64);
  }
  final root = Directory(args[0]);
  final store = WarframeHistoryStore(root);
  final cache = File(p.join(root.path, 'solNodes.json'));
  final nodes =
      await cache.exists() ? parseSolNodes(await cache.readAsString()) : null;
  final written = await rebuildWarframeHistory(
    store,
    ownAccountId: args.length > 1 ? args[1] : null,
    nodeInfo: nodes == null ? null : (id) => nodes[id],
  );
  stdout.writeln('Rebuilt $written session(s) into ${store.historyDir.path}');
}
