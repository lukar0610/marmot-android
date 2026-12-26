import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yamabiko_trial/config.dart';
import 'package:yamabiko_trial/models.dart';

void main() {
  NameRule direct(String input) => NameRule.manual('auto', input, 'direct');
  test('manual direct domains, subdomains and IPv4 prefixes', () {
    expect(direct(' Example.COM. ').line, 'domain,example.com,direct');
    expect(direct('*.Example.com').line, 'suffix,example.com,direct');
    expect(direct('192.0.2.11').line, 'cidr,192.0.2.11/32,direct');
    expect(direct('192.0.2.11/23').line, 'cidr,192.0.2.0/23,direct');
    expect(direct('192.0.2.11/0').line, 'cidr,0.0.0.0/0,direct');
    for (final bad in [
      '',
      '192.0.2.256',
      '192.0.2.3/33',
      '127.1',
      '::1',
      'https://example.org',
      'x:443',
      'x,proxy',
      'x\ny',
    ]) {
      expect(() => direct(bad), throwsFormatException, reason: bad);
    }
  });
  test(
    'stored rules and TOML retain regex escapes and counted repetitions',
    () {
      final rules = [
        NameRule.manual('regex', r'^cdn[0-9]{1,3}\.example\.org$', 'direct'),
        NameRule.manual('ip-regex', r'^192\.0\.2\.\d{1,3}$', 'direct'),
        direct('192.0.2.2'),
      ];
      final cfg = buildConfig(
        const NodeConfig(name: 'A', server: 'a.test:443', password: 'pw'),
        split: SplitMode.rule,
        nameRules: rules,
      );
      for (final r in rules) {
        expect(NameRule.parse(r.line)?.line, r.line);
        expect(NameRule.fromJson(r.toJson())?.line, r.line);
        expect(cfg, contains(jsonEncode(r.line)));
      }
      expect(NameRule.parse('ip-regex,.*,proxy'), isNull);
      expect(
        () => NameRule.manual('regex', 'a' * 1025, 'direct'),
        throwsFormatException,
      );
    },
  );
  test('candidates include unclassified IPs, prefer CN, exclude wholly direct and invalid records', () {
    final snapshot = TrafficSnapshot.fromJson({
      'hosts': [
        {'host': '192.0.2.1', 'label': 'Example network', 'down': 900},
        {'host': 'cdn.test', 'down': 42, 'cn': true},
        {'host': 'off.test', 'down': 100, 'direct_down': 100},
        {'host': 'missing host', 'down': 222},
        {'host': 'mixed.test', 'down': 1000, 'direct_down': 999},
      ],
    });
    expect(candidatesOf(snapshot).map((h) => h.host), [
      'cdn.test',
      '192.0.2.1',
      'mixed.test',
    ]);
    expect(hasDirectRule([direct('192.0.2.1')], '192.0.2.1'), isTrue);
  });
}
