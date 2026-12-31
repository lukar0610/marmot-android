// Custom rule sets for yamabiko (trial / Go core and yamabiko-rs).
//
// The Bettbox UI offers "分流管理 → 自定义规则集": a URL, a behaviour
// (domain / ipcidr) and a target (direct / proxy / block).  Both yamabiko
// cores already understand the resulting rules:
//
//   * trial (Go): `clash-list,<file>,<verdict>` in [route].rules, and its list
//     parser accepts Clash-style / YAML payload / plain domain lines.
//   * yamabiko-rs: `kind|value|verdict` lines (and `@<path>` to include a
//     file) consumed by crates/tsubasa-core/src/rules.rs.
//
// This module downloads a rule set, converts it to either wire format, caches
// the converted file in the app's private files dir and persists the user's
// list in SharedPreferences.  No changes to the Go or Rust cores are needed.
//
// MRS binary rule sets are NOT supported: both cores read text lists.  Use
// YAML (`payload:`), Clash text lists or plain domain/CIDR lists.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'rule_set_convert.dart';

export 'rule_set_convert.dart' show RuleFormat;

class CustomRuleSet {
  final String url;
  final String name;
  final String behavior; // domain | ipcidr
  final String verdict; // direct | proxy | block
  final bool enabled;
  final Set<String> disabled; // canonical 'kind|value' entries turned off

  static const behaviors = ['domain', 'ipcidr'];
  static const verdicts = ['direct', 'proxy', 'block'];

  const CustomRuleSet({
    required this.url,
    required this.name,
    required this.behavior,
    required this.verdict,
    this.enabled = true,
    this.disabled = const {},
  });

  factory CustomRuleSet.fromJson(Object? raw) {
    if (raw is! Map) {
      return const CustomRuleSet(
        url: '',
        name: '',
        behavior: 'domain',
        verdict: 'proxy',
      );
    }
    final url = (raw['url'] as String?)?.trim() ?? '';
    if (url.isEmpty || !isValidUrl(url)) {
      return const CustomRuleSet(
        url: '',
        name: '',
        behavior: 'domain',
        verdict: 'proxy',
      );
    }
    final behavior = raw['behavior'] == 'ipcidr' ? 'ipcidr' : 'domain';
    final verdict = verdicts.contains(raw['verdict'])
        ? '${raw['verdict']}'
        : 'proxy';
    final name = (raw['name'] as String?)?.trim() ?? displayNameOf(url);
    return CustomRuleSet(
      url: url,
      name: name,
      behavior: behavior,
      verdict: verdict,
      enabled: raw['enabled'] != false,
      disabled: (raw['disabled'] is List)
          ? Set<String>.from((raw['disabled'] as List).map((e) => '$e'))
          : const {},
    );
  }

  Map<String, dynamic> toJson() => {
    'url': url,
    'name': name,
    'behavior': behavior,
    'verdict': verdict,
    'enabled': enabled,
    'disabled': disabled.toList(),
  };

  CustomRuleSet copyWith({
    String? url,
    String? name,
    String? behavior,
    String? verdict,
    bool? enabled,
    Set<String>? disabled,
  }) {
    return CustomRuleSet(
      url: url ?? this.url,
      name: name ?? this.name,
      behavior: behavior ?? this.behavior,
      verdict: verdict ?? this.verdict,
      enabled: enabled ?? this.enabled,
      disabled: disabled ?? this.disabled,
    );
  }

  static bool isValidUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  static String guessBehavior(String url) {
    final path = Uri.tryParse(url.trim())?.path.toLowerCase() ?? '';
    return RegExp(r'geoip|ipcidr|(^|[/_.-])ip([/_.-]|$)').hasMatch(path)
        ? 'ipcidr'
        : 'domain';
  }

  static String displayNameOf(String url) {
    final uri = Uri.tryParse(url.trim());
    final leaf = uri?.pathSegments.isEmpty ?? true
        ? uri?.host ?? '规则集'
        : uri!.pathSegments.last;
    return leaf.isEmpty ? '规则集' : leaf;
  }

  bool get isIp => behavior == 'ipcidr';
}

/// One entry inside a downloaded rule set, for the per-domain switch UI.
class RuleEntry {
  final String kind; // suffix | exact | keyword | cidr
  final String value;
  final String key; // canonical 'kind|value'

  const RuleEntry({required this.kind, required this.value, required this.key});
}

/// A downloaded and converted rule set, as persisted for the cores.
class CustomRuleSetFile {
  final String url;
  final String path;
  final String verdict;
  final String behavior;
  final int count;

  const CustomRuleSetFile({
    required this.url,
    required this.path,
    required this.verdict,
    required this.behavior,
    required this.count,
  });

  factory CustomRuleSetFile.fromJson(Object? raw) {
    if (raw is! Map) {
      return const CustomRuleSetFile(
        url: '',
        path: '',
        verdict: 'proxy',
        behavior: 'domain',
        count: 0,
      );
    }
    return CustomRuleSetFile(
      url: (raw['url'] as String?) ?? '',
      path: (raw['path'] as String?) ?? '',
      verdict: (raw['verdict'] as String?) ?? 'proxy',
      behavior: (raw['behavior'] as String?) ?? 'domain',
      count: (raw['count'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
    'url': url,
    'path': path,
    'verdict': verdict,
    'behavior': behavior,
    'count': count,
  };
}

class CustomRuleSetStore {
  final RuleFormat format;
  final Future<String> Function() filesDir;
  final VoidCallback? notify;
  final Future<void> Function()? onChanged;

  List<CustomRuleSet> sets = [];
  List<CustomRuleSetFile> files = [];
  String defaultVerdict = 'proxy';
  DateTime? lastRefresh;
  bool busy = false;
  String lastError = '';

  CustomRuleSetStore({
    required this.format,
    required this.filesDir,
    this.notify,
    this.onChanged,
  });

  int get totalRules => files.fold(0, (a, f) => a + f.count);

  /// `clash-list,<file>,<verdict>` lines for the Go core's [route].rules.
  List<String> configLines() => [
    for (final f in files)
      if (f.path.isNotEmpty && File(f.path).existsSync())
        'clash-list,${f.path},${f.verdict}',
  ];

  /// `@<path>` lines for the Rust core's rules text.
  List<String> wirePaths() => [
    for (final f in files)
      if (f.path.isNotEmpty && File(f.path).existsSync()) '@${f.path}',
  ];

  Future<void> load() async {
    final sp = await SharedPreferences.getInstance();
    try {
      sets = (jsonDecode(sp.getString('customRuleSets') ?? '[]') as List)
          .map(CustomRuleSet.fromJson)
          .where((s) => s.url.isNotEmpty)
          .toList();
    } catch (_) {
      sets = [];
    }
    final ts = sp.getInt('customRuleSetRefresh');
    lastRefresh = ts == null ? null : DateTime.fromMillisecondsSinceEpoch(ts);
    files = [];
    try {
      final cached =
          jsonDecode(sp.getString('customRuleSetFiles') ?? '[]') as List;
      for (final f in _inSetOrder(cached.map(CustomRuleSetFile.fromJson))) {
        if (await _usableFile(File(f.path))) {
          files.add(f);
        } else {
          lastRefresh = null; // retry even if another cached list is usable
        }
      }
    } catch (_) {
      files = [];
      lastRefresh = null;
    }
    defaultVerdict =
        CustomRuleSet.verdicts.contains(sp.getString('customRuleSetDefault'))
        ? sp.getString('customRuleSetDefault')!
        : 'proxy';
    notify?.call();
  }

  // Older converters could write a single bad name that prevents Go starting.
  Future<bool> _usableFile(File file) async {
    try {
      if (!file.existsSync() || file.lengthSync() == 0) return false;
      if (format != RuleFormat.clash) return true;
      return await file
          .openRead()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .every(isValidClashRule);
    } catch (_) {
      return false;
    }
  }

  Future<void> _save() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(
      'customRuleSets',
      jsonEncode(sets.map((s) => s.toJson()).toList()),
    );
    await sp.setString(
      'customRuleSetFiles',
      jsonEncode(files.map((f) => f.toJson()).toList()),
    );
    await sp.setString('customRuleSetDefault', defaultVerdict);
    if (lastRefresh != null) {
      await sp.setInt(
        'customRuleSetRefresh',
        lastRefresh!.millisecondsSinceEpoch,
      );
    } else if (sp.containsKey('customRuleSetRefresh')) {
      await sp.remove('customRuleSetRefresh');
    }
    notify?.call();
  }

  Future<void> persist() => _save();

  /// The entries currently in a set's converted file, in display order.
  List<RuleEntry> entriesOf(int index) {
    if (index < 0 || index >= sets.length) return const [];
    final set = sets[index];
    final matches = files.where((x) => x.url == set.url).toList();
    if (matches.isEmpty) return const [];
    final f = matches.first;
    if (f.path.isEmpty) return const [];
    final file = File(f.path);
    if (!file.existsSync()) return const [];
    final out = <RuleEntry>[];
    List<String> rawLines;
    try {
      rawLines = file.readAsLinesSync();
    } catch (_) {
      return const [];
    }
    for (final raw in rawLines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      String? kind;
      String? value;
      if (format == RuleFormat.wire) {
        final p = line.split('|');
        if (p.length >= 3) {
          kind = p[0];
          value = p[1];
        }
      } else {
        final p = line.split(',');
        if (p.length >= 2) {
          value = p[1].trim().toLowerCase();
          kind = switch (p[0].trim().toUpperCase()) {
            'DOMAIN-SUFFIX' => 'suffix',
            'DOMAIN' => 'exact',
            'DOMAIN-KEYWORD' => 'keyword',
            'IP-CIDR' => 'cidr',
            _ => null,
          };
        }
      }
      if (kind == null || value == null || value.isEmpty) continue;
      final key = '$kind|$value';
      out.add(RuleEntry(kind: kind, value: value, key: key));
    }
    return out;
  }

  /// Both editors must also offer a way to turn entries back on, even when
  /// there is no installed file because the user switched off the last row.
  Iterable<RuleEntry> editableEntriesOf(int index) sync* {
    if (index < 0 || index >= sets.length) return;
    yield* entriesOf(index);
    for (final key in sets[index].disabled) {
      final sep = key.indexOf('|');
      if (sep <= 0 || sep == key.length - 1) continue;
      yield RuleEntry(
        kind: key.substring(0, sep),
        value: key.substring(sep + 1),
        key: key,
      );
    }
  }

  // Later lists win. Restoring a previously empty list must not promote it
  // above a higher-priority list or restore a removed/disabled set.
  List<CustomRuleSetFile> _inSetOrder(Iterable<CustomRuleSetFile> candidates) {
    final byUrl = {for (final f in candidates) f.url: f};
    return [
      for (final set in sets)
        if (set.enabled && byUrl.containsKey(set.url)) byUrl[set.url]!,
    ];
  }

  static void _replace(File target, String body) {
    final tmp = File('${target.path}.tmp');
    try {
      tmp.writeAsStringSync(body, flush: true);
      tmp.renameSync(target.path);
    } finally {
      if (tmp.existsSync()) tmp.deleteSync();
    }
  }

  // Keep the old descriptor when nothing changed. onChanged restarts an
  // active VPN, so even a successful refresh should not call it needlessly.
  CustomRuleSetFile? _install(
    String base,
    CustomRuleSet set,
    List<String> lines,
    CustomRuleSetFile? old,
  ) {
    final out = File('$base.${format == RuleFormat.wire ? 'txt' : 'list'}');
    if (lines.isEmpty) {
      if (out.existsSync()) out.deleteSync();
      return null;
    }
    final contents = '${lines.join('\n')}\n';
    if (old != null &&
        old.path == out.path &&
        old.count == lines.length &&
        old.verdict == set.verdict &&
        old.behavior == set.behavior &&
        out.existsSync()) {
      try {
        if (out.readAsStringSync() == contents) return old;
      } on FormatException {
        // Repair a corrupt installed file from the validated download.
      }
    }
    _replace(out, contents);
    return CustomRuleSetFile(
      url: set.url,
      path: out.path,
      verdict: set.verdict,
      behavior: set.behavior,
      count: lines.length,
    );
  }

  /// Publish an edit only after the local source was read and the new list
  /// was installed. A failed edit must leave the switch and the core in sync.
  Future<String?> setEntryEnabled(int index, String key, bool enabled) async {
    if (busy) return '正在更新中';
    if (index < 0 || index >= sets.length) return '规则集已变更';
    final set = sets[index];
    if (!set.enabled) return '请先启用规则集';
    final next = {...set.disabled};
    if (!(enabled ? next.remove(key) : next.add(key))) return null;
    final updated = set.copyWith(disabled: next);
    final dir = await filesDir();
    if (busy || index >= sets.length || sets[index] != set) return '规则集已变更，请重试';
    const missing = '本地规则缓存不可用，请重新下载';
    if (dir.isEmpty) return missing;
    final base = '$dir/custom_rule_sets/${_hash(set.url)}';
    final byUrl = {for (final f in files) f.url: f};
    try {
      final body = File('$base.raw').readAsStringSync();
      final lines = convert(body, updated, format, checkDownload: true);
      final entry = _install(base, updated, lines, byUrl.remove(set.url));
      if (entry != null) byUrl[set.url] = entry;
    } on FileSystemException {
      return missing;
    } on FormatException {
      return missing;
    }
    sets = [...sets]..[index] = updated;
    final previous = files;
    files = _inSetOrder(byUrl.values);
    await _save();
    if (!listEquals(previous, files)) await onChanged?.call();
    return null;
  }

  Future<void> add(CustomRuleSet set) async {
    sets = [...sets, set];
    if (set.enabled) lastRefresh = null; // the previous batch didn't cover it
    await _save();
    if (set.enabled) await refreshAll();
  }

  Future<void> _detach(String url) async {
    final previousCount = files.length;
    files = [...files]..removeWhere((f) => f.url == url);
    final changed = files.length != previousCount;
    await _save();
    if (changed) await onChanged?.call();
  }

  Future<void> remove(int index) async {
    if (index < 0 || index >= sets.length) return;
    final url = sets[index].url;
    sets = [...sets]..removeAt(index);
    await _detach(url);
  }

  Future<void> setEnabled(int index, bool value) async {
    if (index < 0 || index >= sets.length) return;
    final set = sets[index];
    if (set.enabled == value) return;
    sets = [...sets]..[index] = set.copyWith(enabled: value);
    if (!value) return _detach(set.url);
    lastRefresh = null; // retry on startup if re-installation fails
    await _save();
    await refreshAll();
  }

  Future<void> setDefaultVerdict(String value) async {
    if (!CustomRuleSet.verdicts.contains(value)) return;
    defaultVerdict = value;
    await _save();
  }

  /// Refresh once a day, silently.  Call from AppState.load().
  Future<void> autoRefresh() async {
    final active = sets.where((s) => s.enabled);
    if (active.isEmpty) return;
    if (lastRefresh != null &&
        DateTime.now().difference(lastRefresh!).inHours < 24) {
      // A set with every entry switched off intentionally has no file.
      // An unrelated successful download must not hide a missing list.
      final installed = files.map((f) => f.url).toSet();
      if (active.every(
        (s) => installed.contains(s.url) || s.disabled.isNotEmpty,
      )) {
        return;
      }
    }
    await refreshAll();
  }

  Future<String> refreshAll() async {
    if (busy) return '正在更新中';
    busy = true;
    lastError = '';
    notify?.call();
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..userAgent = 'yamabiko-custom-rules/1.0';
    try {
      final dir = await filesDir();
      if (dir.isEmpty) {
        lastError = '取不到应用目录';
        return lastError;
      }
      final folder = '$dir/custom_rule_sets';
      Directory(folder).createSync(recursive: true);
      final next = {for (final f in files) f.url: f};
      final errors = <String>[];
      for (final set in sets) {
        if (!set.enabled) continue;
        final base = '$folder/${_hash(set.url)}';
        final rawFile = File('$base.raw');
        final old = next[set.url];
        try {
          List<String> lines;
          try {
            final req = await client
                .getUrl(Uri.parse(set.url))
                .timeout(const Duration(seconds: 20));
            final resp = await req.close().timeout(const Duration(seconds: 30));
            if (resp.statusCode != 200) {
              await resp.drain<void>().timeout(const Duration(seconds: 15));
              throw HttpException('HTTP ${resp.statusCode}');
            }
            final body = await resp
                .timeout(const Duration(seconds: 60))
                .transform(utf8.decoder)
                .join();
            if (body.contains('\u0000')) {
              throw const FormatException('MRS binary is not supported');
            }
            if (!sets.contains(set)) continue; // removed during download
            lines = convert(body, set, format, checkDownload: true);
            _replace(rawFile, body);
          } catch (e) {
            errors.add('${set.name}: $e');
            // A malformed response is a failed download too. A re-enabled
            // set may have only its previous raw copy to recover from.
            if (old != null && await _usableFile(File(old.path))) continue;
            if (!sets.contains(set)) continue;
            next.remove(set.url);
            if (!rawFile.existsSync()) continue;
            lines = convert(
              rawFile.readAsStringSync(),
              set,
              format,
              checkDownload: true,
            );
          }
          final entry = _install(base, set, lines, old);
          if (entry == null) {
            next.remove(set.url); // every entry is switched off
          } else {
            next[set.url] = entry;
          }
        } catch (e) {
          errors.add('${set.name}: $e');
        }
      }
      final previous = files;
      files = _inSetOrder(next.values);
      if (errors.isEmpty) lastRefresh = DateTime.now();
      lastError = errors.join('；');
      await _save();
      if (!listEquals(previous, files)) await onChanged?.call();
      return lastError;
    } catch (e) {
      lastError = '$e';
      return lastError;
    } finally {
      client.close(force: true);
      busy = false;
      notify?.call();
    }
  }

  /// Convert one list body to the lines the selected core reads.
  static List<String> convert(
    String body,
    CustomRuleSet set,
    RuleFormat format, {
    bool checkDownload = false,
  }) => convertRuleSet(
    body,
    behavior: set.behavior,
    verdict: set.verdict,
    format: format,
    disabled: set.disabled,
    checkDownload: checkDownload,
  );

  static String _hash(String s) {
    var h = 0x811c9dc5;
    for (final c in s.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }
}
