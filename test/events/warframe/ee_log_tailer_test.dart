import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:rewind/src/events/warframe/ee_log_tailer.dart';

import 'ee_log_fixture.dart';

// Plain test() with real temp files: dart:io inside testWidgets hangs.
void main() {
  late Directory dir;
  late File log;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('ee_tailer_');
    log = File(p.join(dir.path, 'EE.log'));
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('missing file reads nothing', () async {
    expect(await EeLogTailer(log.path).poll(), isNull);
  });

  test('first sight: whole file is backlog, then appends are live', () async {
    log.writeAsStringSync(eeLogHeader());
    final t = EeLogTailer(log.path);
    final first = (await t.poll())!;
    expect(first.backlog, isTrue);
    expect(first.newFile, isFalse);
    expect(first.startOffset, 0);
    expect(first.lines.first, startsWith('0.475 Sys [Diag]'));
    expect(await t.poll(), isNull, reason: 'nothing new');

    log.writeAsStringSync('900.0 Sys [Info]: later\n', mode: FileMode.append);
    final next = (await t.poll())!;
    expect(next.backlog, isFalse);
    expect(next.lines, ['900.0 Sys [Info]: later']);
  });

  test('a partial trailing line waits for its newline', () async {
    log.writeAsStringSync('${eeLogHeader()}901.0 Sys [Info]: half');
    final t = EeLogTailer(log.path);
    final first = (await t.poll())!;
    expect(first.lines.last, isNot(contains('half')));
    log.writeAsStringSync(' done\n', mode: FileMode.append);
    expect((await t.poll())!.lines, ['901.0 Sys [Info]: half done']);
  });

  test('recreated file (new header) is read from byte 0 and is live', () async {
    log.writeAsStringSync(eeLogHeader() + junctionBlock);
    final t = EeLogTailer(log.path);
    await t.poll();
    // The game deletes and recreates EE.log at launch. The new one can be
    // LONGER than our offset by the time we look, so size alone can't tell.
    log.deleteSync();
    log.writeAsStringSync(eeLogHeader(
            local: 'Mon Nov 30 10:00:00 2026',
            utc: 'Mon Nov 30 14:00:00 2026') +
        junctionBlock +
        fissureBlock);
    final read = (await t.poll())!;
    expect(read.newFile, isTrue);
    expect(read.backlog, isFalse);
    expect(read.startOffset, 0);
    expect(read.lines.join('\n'), contains('Mon Nov 30 10:00:00 2026'));
  });

  test('truncated file restarts at 0', () async {
    log.writeAsStringSync(eeLogHeader() + junctionBlock);
    final t = EeLogTailer(log.path, fingerprintBytes: 8);
    await t.poll();
    log.writeAsStringSync(eeLogHeader().substring(0, 40));
    final read = (await t.poll())!;
    expect(read.newFile, isTrue);
    expect(read.startOffset, 0);
  });

  test('a big backlog is read over several polls', () async {
    log.writeAsStringSync(eeLogHeader() + junctionBlock);
    final t = EeLogTailer(log.path, maxReadBytes: 100);
    var polls = 0;
    var lines = 0;
    EeLogRead? r;
    while ((r = await t.poll()) != null) {
      polls++;
      lines += r!.lines.length;
      expect(r.backlog, isTrue);
    }
    expect(polls, greaterThan(3));
    expect(lines, (eeLogHeader() + junctionBlock).split('\n').length - 1);
  });

  test('flushPartial hands over an unterminated last line', () async {
    log.writeAsStringSync('1.0 Sys [Info]: no newline');
    final t = EeLogTailer(log.path);
    expect((await t.poll())!.lines, isEmpty);
    expect(t.flushPartial(), ['1.0 Sys [Info]: no newline']);
    expect(t.flushPartial(), isEmpty);
  });
}
