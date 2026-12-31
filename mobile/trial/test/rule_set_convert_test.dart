import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yamabiko_trial/custom_rule_sets.dart';
import 'package:yamabiko_trial/rule_set_convert.dart';

void main() {
  const yaml = '''
payload:
  - '+.example.com'
  - "www.example.org"
  - ads.tracker
  - IP-CIDR,203.0.113.0/24,no-resolve
  - IP-CIDR6,2001:db8::/32
  - PROCESS-NAME,game.exe
# comment
''';

  test('YAML payload -> wire lines (domain)', () {
    final out = convertRuleSet(
      yaml,
      behavior: 'domain',
      verdict: 'direct',
      format: RuleFormat.wire,
    );
    expect(out, [
      'suffix|example.com|direct',
      'exact|www.example.org|direct',
      'exact|ads.tracker|direct',
    ]);
  });

  test('YAML payload -> clash lines (domain)', () {
    final out = convertRuleSet(
      yaml,
      behavior: 'domain',
      verdict: 'proxy',
      format: RuleFormat.clash,
    );
    expect(out, [
      'DOMAIN-SUFFIX,example.com',
      'DOMAIN,www.example.org',
      'DOMAIN,ads.tracker',
    ]);
  });

  test('ipcidr behavior keeps only IPv4 networks', () {
    final out = convertRuleSet(
      yaml,
      behavior: 'ipcidr',
      verdict: 'block',
      format: RuleFormat.wire,
    );
    expect(out, ['cidr|203.0.113.0/24|block']);
  });

  test('Clash / dnsmasq / +. forms are read', () {
    const clash = '''
DOMAIN-SUFFIX,google.com
DOMAIN,exact.example,proxy
DOMAIN-KEYWORD,tracker
IP-CIDR,198.51.100.0/24
server=/local.test/114.114.114.114
+.another.test
''';
    final out = convertRuleSet(
      clash,
      behavior: 'domain',
      verdict: 'proxy',
      format: RuleFormat.wire,
    );
    expect(
      out,
      containsAll([
        'suffix|google.com|proxy',
        'exact|exact.example|proxy',
        'keyword|tracker|proxy',
        'suffix|local.test|proxy',
        'suffix|another.test|proxy',
      ]),
    );
    expect(out.length, 5);
  });

  test('duplicates collapse and malformed CIDRs are dropped', () {
    final dup = convertRuleSet(
      '+.example.com\n.example.com\n*.example.com\n1.2.3.0/24\n',
      behavior: 'domain',
      verdict: 'direct',
      format: RuleFormat.wire,
    );
    expect(dup, ['suffix|example.com|direct']);

    final bad = convertRuleSet(
      'IP-CIDR,300.1.2.0/24\nIP-CIDR,1.2.3.4/99\nIP-CIDR,10.0.0.0/8\n'
      '010.0.0.0/8\n10.0.0.0/+8\n10.0.0.0/08\n',
      behavior: 'ipcidr',
      verdict: 'direct',
      format: RuleFormat.clash,
    );
    expect(bad, ['IP-CIDR,10.0.0.0/8']);
  });

  test('Clash output contains only names and keywords Go can load', () {
    final longest = '${'abc.' * 63}x';
    final out = convertRuleSet(
      'DOMAIN,bad..example.com\nDOMAIN-SUFFIX,bad!.example\n'
      '${'x' * 64}.example\n$longest.y\nDOMAIN-KEYWORD,bad word\n'
      'DOMAIN-KEYWORD,bad\tword\nOTHER-KIND,bad.example\n'
      'DOMAIN-SUFFIX,_good-name.test\n$longest\nDOMAIN-KEYWORD,ok\n',
      behavior: 'domain',
      verdict: 'proxy',
      format: RuleFormat.clash,
    );
    expect(out, [
      'DOMAIN-SUFFIX,_good-name.test',
      'DOMAIN,$longest',
      'DOMAIN-KEYWORD,ok',
    ]);
  });

  test('disabled entries are dropped', () {
    final out = convertRuleSet(
      yaml,
      behavior: 'domain',
      verdict: 'direct',
      format: RuleFormat.wire,
      disabled: const {'suffix|example.com'},
    );
    expect(
      out,
      containsAll(['exact|www.example.org|direct', 'exact|ads.tracker|direct']),
    );
    expect(out.any((l) => l.contains('example.com')), isFalse);
  });

  group('custom rule cache', () {
    late Directory dir;
    late CustomRuleSetStore store;
    late String body;
    late int status;
    late int changes;
    CustomRuleSetStore open() => CustomRuleSetStore(
      format: RuleFormat.clash,
      filesDir: () async => dir.path,
      onChanged: () async {
        changes++;
      },
    );

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      dir = await Directory.systemTemp.createTemp('custom-rules-');
      addTearDown(() => dir.delete(recursive: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      body = 'one.test\ntwo.test\nPROCESS-NAME,game.exe\n';
      status = 200;
      changes = 0;
      server.listen((req) {
        req.response.statusCode = status;
        req.response.write(body);
        req.response.close();
      });
      store = open();
      await store.add(
        CustomRuleSet(
          url: 'http://127.0.0.1:${server.port}/rules',
          name: 'test',
          behavior: 'domain',
          verdict: 'proxy',
        ),
      );
      expect(store.totalRules, 2);
    });

    test(
      'disabled entries survive restart and refresh, including all off',
      () async {
        for (final name in ['one.test', 'two.test']) {
          await store.setEntryEnabled(0, 'exact|$name', false);
          store = open();
          await store.load();
          expect(store.sets.single.disabled, contains('exact|$name'));
          final remaining = name == 'one.test' ? 1 : 0;
          expect(store.totalRules, remaining);
          expect(await store.refreshAll(), isEmpty);
          expect(store.totalRules, remaining);
        }
        await store.setEntryEnabled(0, 'exact|one.test', true);
        expect(store.entriesOf(0).single.value, 'one.test');
      },
    );

    test(
      'bad update preserves installed file and raw data for toggles',
      () async {
        await store.setEntryEnabled(0, 'exact|one.test', false);
        for (final update in [
          'DOMAIN,bad..example.com\n',
          'new.test\nDOMAIN,bad..example.com\n',
          'PROCESS-NAME,game.exe\n',
        ]) {
          body = update;
          expect(await store.refreshAll(), isNotEmpty);
          expect(store.entriesOf(0).single.value, 'two.test');
        }
        await store.setEntryEnabled(0, 'exact|one.test', true);
        expect(store.entriesOf(0).map((e) => e.value), [
          'one.test',
          'two.test',
        ]);
      },
    );

    test(
      'restoring the first list keeps the later list higher priority',
      () async {
        final first = store.sets.first;
        await store.add(
          first.copyWith(url: '${first.url}2', verdict: 'direct'),
        );
        for (final key in ['exact|one.test', 'exact|two.test']) {
          await store.setEntryEnabled(0, key, false);
        }
        expect(store.files.single.verdict, 'direct');
        await store.setEntryEnabled(0, 'exact|two.test', true);
        expect(store.files.map((f) => f.verdict), ['proxy', 'direct']);
        store = open();
        await store.load();
        expect(store.files.map((f) => f.verdict), ['proxy', 'direct']);
      },
    );

    test('missing download cannot fake a successful toggle', () async {
      final path = store.files.single.path;
      File(path.replaceFirst(RegExp(r'\.list$'), '.raw')).deleteSync();
      await store.setEntryEnabled(0, 'exact|one.test', false);
      expect(store.sets.first.disabled, isEmpty);
      expect(store.totalRules, 2);
      expect(changes, 1);
    });

    test(
      'a failed refresh preserves the installed rules without a raw file',
      () async {
        final path = store.files.single.path;
        File(path.replaceFirst(RegExp(r'\.list$'), '.raw')).deleteSync();
        status = 503;
        expect(await store.refreshAll(), contains('503'));
        expect(store.totalRules, 2);
        expect(changes, 1);
        store = open();
        await store.load();
        expect(store.totalRules, 2);
      },
    );

    test('an invalid download can still restore a re-enabled set', () async {
      await store.setEntryEnabled(0, 'exact|one.test', false);
      await store.setEnabled(0, false);
      body = 'DOMAIN,bad..example.com\n';
      await store.setEnabled(0, true);
      expect(store.lastError, isNotEmpty);
      expect(store.entriesOf(0).single.value, 'two.test');
    });

    test('a fresh first set does not delay retry of a missing set', () async {
      final first = store.sets.single;
      status = 503;
      await store.add(first.copyWith(url: '${first.url}2'));
      expect(store.files, hasLength(1));
      store = open();
      await store.load();
      status = 200;
      await store.autoRefresh();
      expect(store.files, hasLength(2));
    });

    test(
      'all entries switched off still respect the refresh interval',
      () async {
        await store.setEntryEnabled(0, 'exact|one.test', false);
        await store.setEntryEnabled(0, 'exact|two.test', false);
        store = open();
        await store.load();
        body = 'next.test\n';
        await store.autoRefresh();
        expect(store.totalRules, 0);
        await store.refreshAll();
        expect(store.entriesOf(0).single.value, 'next.test');
      },
    );

    test('removing a disabled set does not restart the VPN', () async {
      await store.setEnabled(0, false);
      expect(changes, 2);
      await store.remove(0);
      expect(changes, 2);
      expect(store.sets, isEmpty);
    });

    test('retry a failed re-enable even with some disabled entries', () async {
      final path = store.files.single.path;
      await store.setEntryEnabled(0, 'exact|one.test', false);
      await store.setEnabled(0, false);
      File(path.replaceFirst(RegExp(r'\.list$'), '.raw')).deleteSync();
      status = 503;
      await store.setEnabled(0, true);
      expect(store.lastError, contains('503'));
      store = open();
      await store.load();
      status = 200;
      await store.autoRefresh();
      expect(store.entriesOf(0).single.value, 'two.test');
    });

    test('no VPN restart for an unchanged or rejected download', () async {
      expect(await store.refreshAll(), isEmpty);
      expect(changes, 1);
      status = 503;
      expect(await store.refreshAll(), contains('503'));
      status = 200;
      body = 'bad..name.test';
      expect(await store.refreshAll(), isNotEmpty);
      expect(changes, 1);
      body = 'one.test\nthree.test\n';
      expect(await store.refreshAll(), isEmpty);
      expect(changes, 2);
      expect(store.entriesOf(0).last.value, 'three.test');
    });

    test(
      'a malformed IPv4 entry rejects a partial IP update, not IPv6',
      () async {
        const networks = '10.0.0.0/8\n2001:db8::/32\n';
        final ip = store.sets.single.copyWith(behavior: 'ipcidr');
        List<String> parse(String text) => CustomRuleSetStore.convert(
          text,
          ip,
          RuleFormat.clash,
          checkDownload: true,
        );
        expect(parse(networks), ['IP-CIDR,10.0.0.0/8']);
        expect(
          () => parse('${networks}IP-CIDR,300.1.2.0/24'),
          throwsFormatException,
        );
      },
    );

    test('startup excludes a previously cached malformed list', () async {
      await File(store.files.single.path)
          .writeAsString('DOMAIN,bad..example.com\n');
      store = open();
      await store.load();
      expect(store.configLines(), isEmpty);
      expect(store.sets, hasLength(1));
      await store.autoRefresh();
      expect(store.totalRules, 2);
    });
  });
}
