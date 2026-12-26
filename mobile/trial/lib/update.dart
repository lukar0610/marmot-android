// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// App self-update: where the client looks for a newer build, and how the
// package it downloads is checked before the system installer is asked to
// install it.
//
// Each signed release includes a small manifest (what `tool/update_manifest.py`
// writes at release time):
//
//   {"version": "2.0.17", "notes": "...",
//    "apks": {"arm64-v8a": {"url": "...", "size": 30586247, "sha256": "..."}, ...}}
//
// Fall back to the manifest if GitHub's API is rate limited.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:yamabiko_core/yamabiko_core.dart';

import 'theme.dart';

const _repository = 'lukar0610/marmot-android';

/// The same release's manifest, available without GitHub API quota.
const kUpdateManifestUrl =
    'https://github.com/$_repository/releases/latest/download/'
    'yamabiko-android-update.json';

const kUpdateReleaseUrl =
    'https://api.github.com/repos/$_repository/releases/latest';

class UpdateAsset {
  final String url;
  final int size;
  final String sha256;
  const UpdateAsset({
    required this.url,
    required this.size,
    required this.sha256,
  });
}

class UpdateInfo {
  final String version;
  final String notes;
  final Map<String, UpdateAsset> apks;
  const UpdateInfo({
    required this.version,
    required this.notes,
    required this.apks,
  });

  UpdateAsset? forAbi(String abi) => apks[abi];
}

/// Compares dotted version strings: positive when [a] is newer than [b]
/// ("2.0.17" against "2.0.16"). A part that is not a number counts as 0.
int compareVersions(String a, String b) {
  final pa = a.split('.');
  final pb = b.split('.');
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final x = i < pa.length ? (int.tryParse(pa[i]) ?? 0) : 0;
    final y = i < pb.length ? (int.tryParse(pb[i]) ?? 0) : 0;
    if (x != y) return x > y ? 1 : -1;
  }
  return 0;
}

/// Parses the manifest served by the file host. Null when [text] is not one.
UpdateInfo? parseManifest(String text) {
  try {
    final m = jsonDecode(text);
    if (m is! Map) return null;
    final version = m['version'];
    final apks = m['apks'];
    if (version is! String || apks is! Map) return null;
    final out = <String, UpdateAsset>{};
    apks.forEach((k, v) {
      if (k is! String || v is! Map) return;
      final url = v['url'];
      final size = v['size'];
      final sha = v['sha256'];
      if (url is String && size is num) {
        out[k] = UpdateAsset(
          url: url,
          size: size.toInt(),
          sha256: sha is String ? sha : '',
        );
      }
    });
    if (out.isEmpty) return null;
    return UpdateInfo(
      version: version,
      notes: (m['notes'] ?? '').toString(),
      apks: out,
    );
  } catch (_) {
    return null;
  }
}

/// Parses GitHub's "latest release" answer: `tag_name` (v2.0.17), `body` as
/// notes, and the `yamabiko-android-<abi>-<version>.apk` assets (GitHub puts
/// each asset's SHA-256 in `digest`).
UpdateInfo? parseGithubRelease(String text) {
  try {
    final m = jsonDecode(text);
    if (m is! Map) return null;
    final tag = m['tag_name'];
    if (tag is! String || tag.isEmpty) return null;
    final version = tag.startsWith('v') ? tag.substring(1) : tag;
    final re = RegExp(
      '^yamabiko-android-(arm64-v8a|armeabi-v7a|x86_64)-'
      '${RegExp.escape(version)}'
      r'\.apk$',
    );
    final out = <String, UpdateAsset>{};
    final assets = m['assets'];
    if (assets is List) {
      for (final a in assets) {
        if (a is! Map) continue;
        final name = a['name'];
        final url = a['browser_download_url'];
        final size = a['size'];
        if (name is! String || url is! String || size is! num) continue;
        final hit = re.firstMatch(name);
        if (hit == null) continue;
        final digest = a['digest'];
        var sha = '';
        if (digest is String && digest.startsWith('sha256:')) {
          sha = digest.substring(7);
        }
        out[hit.group(1)!] = UpdateAsset(
          url: url,
          size: size.toInt(),
          sha256: sha,
        );
      }
    }
    if (out.isEmpty) return null;
    return UpdateInfo(
      version: version,
      notes: (m['body'] ?? '').toString(),
      apks: out,
    );
  } catch (_) {
    return null;
  }
}

Future<String?> _get(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await client.getUrl(uri).timeout(const Duration(seconds: 10));
    req.headers.set('User-Agent', 'Yamabiko-Android/$kAppVersion');
    req.headers.set('Accept', 'application/json');
    final res = await req.close().timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) return null;
    return await res
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 20));
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// Looks for the newest release: GitHub's release answer first, the
/// project's manifest after. Null when neither could be had.
Future<UpdateInfo?> fetchUpdateInfo() async {
  final gh = await _get(Uri.parse(kUpdateReleaseUrl));
  if (gh != null) {
    final info = parseGithubRelease(gh);
    if (info != null && _usable(info)) return info;
  }
  final text = await _get(Uri.parse(kUpdateManifestUrl));
  if (text != null) {
    final info = parseManifest(text);
    if (info != null && _usable(info)) return info;
  }
  return null;
}

Future<String> _sha256Of(File f) async {
  final d = await sha256.bind(f.openRead()).first;
  return d.toString();
}

// A mirror is only a byte transport. Never use its version, digest or URL
// to decide what should be installed.
bool _usable(UpdateInfo info) => info.apks.entries.every(
  (e) => _officialAsset(info.version, e.key, e.value),
);

bool _officialAsset(String version, String abi, UpdateAsset a) =>
    RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version) &&
    const ['arm64-v8a', 'armeabi-v7a', 'x86_64'].contains(abi) &&
    a.url ==
        'https://github.com/$_repository/releases/download/v$version/'
            'yamabiko-android-$abi-$version.apk' &&
    a.size > 0 &&
    a.size <= 256 * 1024 * 1024 &&
    RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(a.sha256);

typedef UpdateProgress = void Function(int got, int total);
typedef UpdateTransfer = Future<void> Function(
  Uri url,
  File part,
  int size,
  UpdateProgress report,
);

Future<void> _httpDownload(
  Uri url,
  File part,
  int size,
  UpdateProgress report,
) async {
  const idle = Duration(seconds: 12);
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  // A trickle should not keep a broken route alive indefinitely either.
  final limit = Timer(
    const Duration(minutes: 10),
    () => client.close(force: true),
  );
  try {
    final req = await client.getUrl(url).timeout(idle);
    req.headers.set('User-Agent', 'Yamabiko-Android/$kAppVersion');
    req.headers.set('Accept-Encoding', 'identity');
    final res = await req.close().timeout(idle);
    if (res.statusCode != 200 ||
        res.headers.contentType?.mimeType == 'text/html' ||
        (res.contentLength >= 0 && res.contentLength != size)) {
      throw StateError('无效下载响应：HTTP ${res.statusCode}');
    }
    var got = 0;
    final sink = part.openWrite();
    try {
      await sink.addStream(
        res.timeout(idle).map((chunk) {
          got += chunk.length;
          if (got > size) throw StateError('安装包超出预期大小');
          report(got, size);
          return chunk;
        }),
      );
    } finally {
      await sink.close();
    }
  } finally {
    limit.cancel();
    client.close(force: true);
  }
}

Future<void> _vpnDownload(
  Uri url,
  File part,
  int size,
  UpdateProgress report,
) async {
  // Go writes the file directly, with its own idle and total timeouts.
  final poll = Timer.periodic(const Duration(milliseconds: 350), (_) {
    try {
      report(part.lengthSync(), size);
    } on FileSystemException {
      // The background thread has not created the file yet.
    }
  });
  try {
    await YamabikoCore.downloadRelease(url.toString(), part.path, size);
  } finally {
    poll.cancel();
  }
}

/// Retry from byte zero on a different route. The validated cache is the
/// only file ever handed to the installer; partial downloads are disposable.
Future<String> downloadUpdatePackage(
  UpdateInfo info,
  String abi, {
  required UpdateProgress onProgress,
  void Function(String)? onRoute,
  bool connected = false,
  bool preferProxy = false,
  String? cacheDir,
  UpdateTransfer httpDownload = _httpDownload,
  UpdateTransfer vpnDownload = _vpnDownload,
}) async {
  final asset = info.forAbi(abi);
  if (asset == null) throw StateError('没有适配本机 ($abi) 的安装包');
  if (!_officialAsset(info.version, abi, asset)) {
    throw StateError('更新地址或校验信息无效，请重新检查更新');
  }
  final cache = cacheDir ?? await YamabikoCore.cacheDir();
  if (cache.isEmpty) throw StateError('拿不到应用的缓存目录');
  final dir = await Directory('$cache/updates').create(recursive: true);
  final file = File('${dir.path}/yamabiko-android-$abi-${info.version}.apk');
  final part = File('${file.path}.part');
  Future<bool> intact(File f) async =>
      await f.exists() &&
      await f.length() == asset.size &&
      await _sha256Of(f) == asset.sha256.toLowerCase();
  if (await part.exists()) await part.delete();
  if (await intact(file)) {
    onProgress(asset.size, asset.size);
    return file.path;
  }
  if (await file.exists()) await file.delete();
  final url = Uri.parse(asset.url);
  final mirror = Uri.parse('https://gh-proxy.com/${asset.url}');
  final routes = [
    if (preferProxy) ('GH-Proxy', mirror, httpDownload),
    if (connected) ('VPN 隧道', url, vpnDownload),
    ('GitHub', url, httpDownload),
    if (!preferProxy) ('GH-Proxy', mirror, httpDownload),
  ];
  final errors = <String>[];
  for (final (name, source, transfer) in routes) {
    onRoute?.call(name);
    onProgress(0, asset.size);
    try {
      await transfer(source, part, asset.size, onProgress);
      if (!await intact(part)) {
        errors.add('$name 文件大小或 SHA-256 不符');
        continue;
      }
      await part.rename(file.path);
      onProgress(asset.size, asset.size);
      return file.path;
    } on FileSystemException {
      throw StateError('无法写入更新缓存，请检查存储空间');
    } catch (e) {
      errors.add('$name ${e is TimeoutException ? '超时' : '下载失败'}');
    } finally {
      if (await part.exists()) await part.delete();
    }
  }
  throw StateError('${errors.join('；')}。请切换网络或节点后重试');
}
