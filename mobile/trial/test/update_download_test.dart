import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yamabiko_trial/update.dart';

void main() {
  const abi = 'arm64-v8a';
  const url =
      'https://github.com/lukar0610/marmot-android/releases/download/v2.12.0/yamabiko-android-arm64-v8a-2.12.0.apk';
  const data = [1, 2, 3, 4];
  UpdateInfo info({String? digest, String source = url}) => UpdateInfo(
    version: '2.12.0',
    notes: '',
    apks: {
      abi: UpdateAsset(
        url: source,
        size: data.length,
        sha256: digest ?? sha256.convert(data).toString(),
      ),
    },
  );
  late Directory cache;
  setUp(() async {
    cache = await Directory.systemTemp.createTemp('update-test');
  });
  tearDown(() async {
    await cache.delete(recursive: true);
  });
  test('stalled VPN and wrong digest fall back to GH-Proxy, reuse only verified APK', () async {
    final routes = <String>[];
    final sources = <String>[];
    Future<String> download() => downloadUpdatePackage(
      info(),
      abi,
      cacheDir: cache.path,
      connected: true,
      onProgress: (_, _) {},
      onRoute: routes.add,
      vpnDownload: (u, f, size, report) async {
        await f.writeAsBytes([1]);
        throw TimeoutException('idle');
      },
      httpDownload: (u, f, size, report) async {
        expect(f.existsSync(), isFalse);
        sources.add(u.toString());
        await f.writeAsBytes(u.host == 'github.com' ? [4, 3, 2, 1] : data);
      },
    );
    final path = await download();
    expect(await File(path).readAsBytes(), data);
    expect(File('$path.part').existsSync(), isFalse);
    expect(await download(), path);
    expect(routes, ['VPN 隧道', 'GitHub', 'GH-Proxy']);
    expect(sources, [url, 'https://gh-proxy.com/$url']);
  });
  test(
    'proxy first, truncated and corrupt downloads leave no installable file',
    () async {
      final routes = <String>[];
      await expectLater(
        downloadUpdatePackage(
          info(),
          abi,
          cacheDir: cache.path,
          preferProxy: true,
          onProgress: (_, _) {},
          onRoute: routes.add,
          httpDownload: (u, f, size, report) async {
            await f.writeAsBytes(u.host == 'github.com' ? [4, 3, 2, 1] : [1]);
          },
        ),
        throwsStateError,
      );
      expect(routes, ['GH-Proxy', 'GitHub']);
      expect(Directory('${cache.path}/updates').listSync(), isEmpty);
    },
  );
  test(
    'missing digest or unexpected APK URL cannot enter the downloader',
    () async {
      for (final manifest in [
        info(digest: ''),
        info(source: 'https://example.org/test.apk'),
      ]) {
        await expectLater(
          downloadUpdatePackage(
            manifest,
            abi,
            cacheDir: cache.path,
            onProgress: (_, _) {},
            httpDownload: (_, _, _, _) async => fail('unexpected request'),
          ),
          throwsStateError,
        );
      }
      expect(cache.listSync(), isEmpty);
    },
  );
}
