import 'app_state.dart';
import 'models.dart';
import 'pages/traffic_page.dart' show candidatesOf, trafficSpan;
import 'widgets.dart' show formatBytes;

class TrafficDetailsBridge {
  static final _address = RegExp(r'^[0-9.]+$|:');

  // The core already ranks and caps these lists. Send only the active one;
  // title, subtitle, bytes, direct bytes, and (for candidates) rule state.
  List<Object> _host(TrafficHost h, Set<String>? direct) {
    final swap = h.label.isNotEmpty && _address.hasMatch(h.host);
    return [
      swap ? h.label : h.host,
      swap ? h.host : h.label,
      h.total,
      h.directTotal,
      if (direct != null) direct.contains(h.host),
    ];
  }

  Map<String, Object?> read(AppState s, String route) {
    final t = s.traffic;
    if (t == null) return const {};
    final span = s.trafficRangeDays;
    switch (route) {
      case 'hosts':
      case 'candidates':
      case 'trafficApps':
        final candidates = route == 'candidates';
        final direct = candidates
            ? {
                for (final r in s.nameRules)
                  if (r.verdict == 'direct') r.value,
              }
            : null;
        return {
          'trafficBytes': t.total,
          'trafficRanks': [
            if (route == 'trafficApps')
              for (final a in t.apps) [a.app, '', a.total, a.directTotal]
            else
              for (final h in candidates ? candidatesOf(t) : t.hosts)
                _host(h, direct),
          ],
        };
      case 'savings':
        // Days covers the entire ledger, not just the selected range.
        return {
          'trafficSaved': formatBytes(
            t.days.fold<int>(0, (sum, d) => sum + d.directTotal),
          ),
          'trafficSpan': trafficSpan(span),
          'trafficDaily': [
            for (final d in t.days) [d.day, d.directTotal],
          ],
        };
      case 'hours':
        return {
          'trafficSpan': trafficSpan(span),
          // The shell's 'bars' already contains hourly buckets for today.
          if (span != 1)
            'trafficHourly': [
              for (final h in t.hours)
                [
                  '${h.hour.toString().padLeft(2, '0')}:00',
                  h.total,
                  h.directUp + h.directDown,
                ],
            ],
        };
      default:
        return const {};
    }
  }

  Future<String?> handle(AppState s, String action, dynamic arg) async {
    if (action != 'traffic.direct' || arg is! String) return null;
    final host = arg;
    if (s.nameRules.any((r) => r.value == host && r.verdict == 'direct')) {
      return '已经有直连规则：$host';
    }
    // Rows may have changed since the last render. Never apply by rank.
    final t = s.traffic;
    if (t == null ||
        host.isEmpty ||
        RegExp(r'[,\s]').hasMatch(host) ||
        !candidatesOf(t).any((h) => h.host == host)) {
      return '直连候选已更新，请重新选择';
    }
    await s.setNameRules([...s.nameRules, NameRule('domain', host, 'direct')]);
    return '已加直连规则：$host';
  }
}
