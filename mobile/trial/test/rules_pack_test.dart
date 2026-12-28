import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yamabiko_trial/rules_pack.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('rules-'));
  tearDown(() async => dir.delete(recursive: true));
  final content = utf8.encode('updated.example\n');
  final entry = {
    'file': 'gfw.txt',
    'sha256': sha256.convert(content).toString(),
    'count': 1,
  };
  List<int> manifest(List entries) =>
      utf8.encode(jsonEncode({'version': 'v2', 'lists': entries}));

  test('failed batch keeps old files and cleans up staging', () async {
    final old = File('${dir.path}/gfw.txt');
    await old.writeAsString('old.example\n');
    for (final fail in [false, true]) {
      await expectLater(
        installRulesPack(dir, (file) async {
          if (file == 'manifest.json') {
            return manifest([
              entry,
              {...entry, 'file': 'direct.txt'},
            ]);
          }
          if (file == 'gfw.txt') return content;
          if (fail) throw const HttpException('offline');
          return [0];
        }),
        throwsA(fail ? isA<HttpException>() : isA<FormatException>()),
      );
      expect(await old.readAsString(), 'old.example\n');
      expect(await dir.list().length, 1);
    }
  });

  test(
    'empty, unknown and invalid entries cannot report a successful refresh',
    () async {
      for (final entries in [
        [],
        [
          {...entry, 'file': '../outside.txt'},
        ],
        [
          {...entry, 'sha256': ''},
        ],
        [entry, entry],
      ]) {
        await expectLater(
          installRulesPack(dir, (file) async {
            expect(file, 'manifest.json');
            return manifest(entries);
          }),
          throwsFormatException,
        );
      }
      expect(await dir.list().length, 0);
    },
  );

  test('successful refresh reports changes only when bytes changed', () async {
    var downloads = 0;
    Future<List<int>> fetch(String file) async {
      if (file == 'manifest.json') return manifest([entry]);
      downloads++;
      return content;
    }

    final first = await installRulesPack(dir, fetch);
    expect(first.version, 'v2');
    expect(first.counts, {'gfw.txt': 1});
    expect(first.changed, isTrue);
    expect((await installRulesPack(dir, fetch)).changed, isFalse);
    expect(downloads, 1);
  });
}
