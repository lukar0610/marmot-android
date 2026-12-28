import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'models.dart';

/// Verify the whole download before replacing any file used by the tunnel.
/// Only the built-in filenames can become local paths or download targets.
Future<({String version, Map<String, int> counts, bool changed})>
installRulesPack(
  Directory folder,
  Future<List<int>> Function(String file) fetch,
) async {
  final manifest = jsonDecode(utf8.decode(await fetch('manifest.json')));
  if (manifest is! Map || manifest['lists'] is! List) {
    throw const FormatException('规则包清单格式不对');
  }
  final version = '${manifest['version'] ?? ''}'.trim();
  if (version.isEmpty) throw const FormatException('缺少规则包版本');
  final known = {for (final list in kRuleLists) list.file};
  final counts = <String, int>{};
  final hashes = <String, String>{};
  for (final item in manifest['lists'] as List) {
    if (item is! Map || item['file'] is! String) {
      throw const FormatException('规则包条目格式不对');
    }
    final file = item['file'] as String;
    if (!known.contains(file)) {
      continue; // Future lists are not used by this build.
    }
    final hash = '${item['sha256'] ?? ''}'.toLowerCase();
    final count = item['count'] ?? 0;
    if (hashes.containsKey(file) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
        count is! int ||
        count < 0) {
      throw FormatException('$file 清单条目无效');
    }
    counts[file] = count;
    hashes[file] = hash;
  }
  if (hashes.isEmpty) throw const FormatException('规则包清单没有可用列表');

  await folder.create(recursive: true);
  final staging = await folder.createTemp('.update-');
  final pending = <File, File>{};
  try {
    for (final entry in hashes.entries) {
      final file = entry.key;
      final dest = File('${folder.path}/$file');
      if (await dest.exists() &&
          (await sha256.bind(dest.openRead()).first).toString() == entry.value) {
        continue;
      }
      final bytes = await fetch(file);
      if (bytes.isEmpty || sha256.convert(bytes).toString() != entry.value) {
        throw FormatException('$file 下载不完整或校验失败');
      }
      final staged = File('${staging.path}/$file');
      await staged.writeAsBytes(bytes, flush: true);
      pending[staged] = dest;
    }
    for (final entry in pending.entries) {
      await entry.key.rename(entry.value.path);
    }
    return (version: version, counts: counts, changed: pending.isNotEmpty);
  } finally {
    await staging.delete(recursive: true);
  }
}
