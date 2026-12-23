import 'dart:convert';

import 'package:yamabiko_core/yamabiko_core.dart';

import 'app_state.dart';

class SettingsDetailsBridge {
  bool _pulling = false;
  int _logRevision = 0;
  bool _listing = false;
  List<Map<String, String>>? _apps;

  Map<String, Object?> read(AppState s, String route) {
    if (route == 'logs') {
      return {'logBuf': s.logBuf, 'logRevision': _logRevision};
    }
    return {
      'perAppMode': s.perAppMode,
      'perApp': s.perApp,
      'appsLoaded': _apps != null,
      'installedApps': _apps ?? const [],
    };
  }

  Future<String?> handle(AppState s, String action, dynamic arg) async {
    switch (action) {
      case 'settings.logs':
        if (_pulling) return null;
        _pulling = true;
        try {
          await s.pullLogs();
        } finally {
          _pulling = false;
          // A refresh can complete without changing the log buffer.
          _logRevision++;
        }
      case 'settings.apps':
        if (_listing) return null;
        _listing = true;
        try {
          final raw = jsonDecode(await YamabikoCore.listApps()) as List;
          final apps = <Map<String, String>>[];
          // Multiple launcher activities can refer to the same VPN package.
          final seen = <String>{};
          for (final row in raw.whereType<Map>()) {
            final pkg = row['package'];
            if (pkg is! String || pkg.isEmpty || !seen.add(pkg)) continue;
            apps.add({
              'package': pkg,
              'label': row['label']?.toString() ?? pkg,
              'icon': row['icon']?.toString() ?? '',
            });
          }
          _apps = apps;
        } catch (_) {
          _apps ??= [];
          return '读取应用列表失败';
        } finally {
          _listing = false;
        }
      case 'settings.mode':
        if (arg is String && const {'off', 'allow', 'block'}.contains(arg)) {
          s.setPerAppMode(arg);
        }
      case 'settings.toggle':
        if (s.perAppMode == 'off' ||
            arg is! String ||
            _apps?.any((app) => app['package'] == arg) != true) {
          return null;
        }
        final next = [...s.perApp];
        if (!next.remove(arg)) next.add(arg);
        s.setPerApp(next);
      case 'settings.clear':
        s.setPerApp(const []);
    }
    return null;
  }
}
