// Pure Dart converter: a downloaded rule-set body -> the line format the
// yamabiko cores read.  Kept free of Flutter / shared_preferences so it can be
// unit-tested with the plain Dart SDK (see rule_set_convert_test.dart).

import 'dart:convert';

enum RuleFormat { clash, wire }

bool _validIPv4Cidr(String v) {
  final parts = v.split('/');
  if (parts.length != 2) return false;
  final bits = int.tryParse(parts[1]);
  if (bits == null || bits < 0 || bits > 32 || parts[1] != '$bits') {
    return false;
  }
  final octets = parts[0].split('.');
  if (octets.length != 4) return false;
  for (final o in octets) {
    final n = int.tryParse(o);
    if (n == null || n < 0 || n > 255 || o != '$n') return false;
  }
  return true;
}

final _domain = RegExp(r'^[a-z0-9_-]{1,63}(?:\.[a-z0-9_-]{1,63})*$');
final _invalidKeyword = RegExp(r'''[ \t,]|^['"]*$''');

/// Check a converted line (including legacy caches) against listEntry,
/// cleanName and validName in internal/names/rules.go.
bool isValidClashRule(String line) {
  final comma = line.indexOf(',');
  if (comma < 0) return false;
  final value = line.substring(comma + 1).trim();
  switch (line.substring(0, comma)) {
    case 'IP-CIDR':
      return _validIPv4Cidr(value);
    case 'DOMAIN-KEYWORD':
      return !_invalidKeyword.hasMatch(value);
    case 'DOMAIN':
    case 'DOMAIN-SUFFIX':
      var start = value.startsWith('*') ? 1 : 0;
      if (value.startsWith('+', start)) start++;
      var end = value.length;
      while (start < end && value[start] == '.') {
        start++;
      }
      while (start < end && value[end - 1] == '.') {
        end--;
      }
      return end - start <= 253 &&
          _domain.hasMatch(value.substring(start, end));
    default:
      return false;
  }
}

/// [behavior] is 'domain' or 'ipcidr'; [verdict] is 'direct' / 'proxy' /
/// 'block'.  Supported input: YAML `payload:` lists (`+.example.com`, quoted
/// domains), Clash text lists (`DOMAIN-SUFFIX,`, `DOMAIN,`, `DOMAIN-KEYWORD,`,
/// `IP-CIDR,`), dnsmasq `server=/.../`, plain domains and bare IPv4 CIDRs.
/// Lines of other kinds (IP-CIDR6, PROCESS-NAME, IP-ASN, ...) are skipped.
/// [checkDownload] rejects empty or malformed replacements rather than
/// silently installing part of a list over a working copy.
List<String> convertRuleSet(
  String body, {
  required String behavior,
  required String verdict,
  required RuleFormat format,
  Set<String> disabled = const {},
  bool checkDownload = false,
}) {
  final out = <String>[];
  final seen = <String>{};
  for (final raw in const LineSplitter().convert(body)) {
    var line = raw.trim();
    if (line.isEmpty || line == 'payload:') continue;
    if (line.startsWith('#') || line.startsWith('//') || line.startsWith(';')) {
      continue;
    }
    final comment = line.indexOf(' #');
    if (comment >= 0) line = line.substring(0, comment).trim();
    if (line.startsWith('- ')) line = line.substring(2).trim();
    line = line
        .replaceFirst(RegExp(r"^[\x27\x22]"), '')
        .replaceFirst(RegExp(r"[\x27\x22]$"), '');
    if (line.isEmpty) continue;

    String? kind;
    String value = '';
    final comma = line.split(',');
    if (comma.length >= 2 && !line.startsWith('server=/')) {
      final head = comma[0].trim().toUpperCase();
      value = comma[1].trim();
      if (head == 'DOMAIN-SUFFIX') kind = 'suffix';
      if (head == 'DOMAIN' || head == 'FULL') kind = 'exact';
      if (head == 'DOMAIN-KEYWORD') kind = 'keyword';
      if (head == 'IP-CIDR') kind = 'cidr';
      if (kind == null) continue; // never read an unsupported kind as a domain
    }
    if (kind == null) {
      if (line.startsWith('+.')) {
        kind = 'suffix';
        value = line.substring(2);
      } else if (line.startsWith('*.')) {
        kind = 'suffix';
        value = line.substring(2);
      } else if (line.startsWith('.')) {
        kind = 'suffix';
        value = line.substring(1);
      } else if (line.startsWith('server=/')) {
        kind = 'suffix';
        value = line.substring(8).split('/').first;
      } else if (line.contains('/')) {
        kind = 'cidr';
        value = line;
      } else if (line.contains('.') && !line.contains(' ')) {
        kind = 'exact';
        value = line;
      }
    }
    if (kind == null) continue;
    value = value.toLowerCase().trim();
    if (format == RuleFormat.wire && value.isEmpty) continue;
    if (kind == 'cidr') {
      if (behavior != 'ipcidr') continue; // domain sets drop CIDR lines
      if (format == RuleFormat.wire && !_validIPv4Cidr(value)) continue;
    } else if (behavior == 'ipcidr') {
      continue; // ipcidr sets drop domain lines
    }
    final wire = format == RuleFormat.clash
        ? switch (kind) {
            'suffix' => 'DOMAIN-SUFFIX,$value',
            'exact' => 'DOMAIN,$value',
            'keyword' => 'DOMAIN-KEYWORD,$value',
            'cidr' => 'IP-CIDR,$value',
            _ => '',
          }
        : '$kind|$value|$verdict';
    if (format == RuleFormat.clash && !isValidClashRule(wire)) {
      if (checkDownload) {
        if (kind != 'cidr') throw const FormatException('无效的域名或关键词');
        if (!value.contains(':')) throw const FormatException('无效的 IPv4 网段');
      }
      continue; // IPv6 is not supported by the IPv4 router
    }
    if (wire.isEmpty || !seen.add(wire)) continue;
    if (disabled.contains('$kind|$value')) continue;
    out.add(wire);
    if (out.length >= 200000) break;
  }
  // Every valid entry may be disabled; the raw list is still usable.
  if (checkDownload && seen.isEmpty) {
    throw const FormatException('没有可用的规则');
  }
  return out;
}
