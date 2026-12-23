import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Source-level guards for rules a widget test can't see everywhere at once.
void main() {
  final files = Directory('lib/src/ui')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  List<String> offenders(bool Function(String line) bad) => [
        for (final f in files)
          for (final (i, line) in f.readAsLinesSync().indexed)
            if (!line.trimLeft().startsWith('//') && bad(line))
              '${f.path}:${i + 1}: ${line.trim()}',
      ];

  test('no text under 12 px', () {
    final size = RegExp(r'fontSize:\s*(\d+(?:\.\d+)?)\s*[,)]');
    expect(
        offenders((l) =>
            size.allMatches(l).any((m) => double.parse(m.group(1)!) < 12)),
        isEmpty);
  });

  test('only bundled fonts: a literal family falls back to the OS font', () {
    expect(
        offenders((l) => RegExp("fontFamily:\\s*['\"]").hasMatch(l)), isEmpty);
  });

  test('implicit animations honour Reduce Motion (see motion())', () {
    final animated = RegExp(
        r'Animated(?:Size|Container|Opacity|Rotation|Switcher|CrossFade)\(');
    final bad = <String>[];
    for (final f in files) {
      final src = f.readAsStringSync();
      for (final m in animated.allMatches(src)) {
        final at = src.indexOf('duration:', m.end);
        final value = src.substring(at + 9, at + 120).trimLeft();
        if (value.startsWith('const Duration')) bad.add('${f.path}: ${m[0]}');
      }
    }
    expect(bad, isEmpty);
  });
}
