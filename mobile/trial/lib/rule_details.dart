import 'app_state.dart';
import 'custom_rule_sets.dart';
import 'models.dart';
import 'pages/split_page.dart' show nameReasonLabel, nameVerdictLabel;
import 'widgets.dart' show formatBytes;

class RuleDetailsBridge {
  // A pack refresh may insert list rules ahead of an open manual editor.
  final _ids = Expando<int>();
  int _serial = 0;
  int _id(Object item) => _ids[item] ??= ++_serial;
  String _result = '';
  bool _updating = false;
  int _lookup = 0;

  // Parse the converted file once on open, not on every telemetry tick. Keep
  // disabled keys visible even though the core's generated file omits them.
  static const _size = 100;
  String _url = '';
  List<String> _all = [], _matches = [];
  int _page = 0;

  Map<String, Object?> read(AppState s, String route) {
    final store = s.customSets;
    if (route == 'entries') {
      final i = store.sets.indexWhere((e) => e.url == _url);
      if (i < 0) return {};
      final set = store.sets[i];
      final keys = _matches.skip(_page * _size).take(_size);
      return {
        'entryTitle': '${set.name} · ${_matches.length}/${_all.length}',
        'entryPage': _page,
        'entryPages': (_matches.length / _size).ceil(),
        'entryKeys': keys.toList(),
        'disabledKeys': keys.where(set.disabled.contains).toList(),
      };
    }
    if (_url.isNotEmpty) {
      _url = '';
      _matches = _all = [];
    }
    if (route == 'sets') {
      return {
        'setDefault': store.defaultVerdict,
        'setBusy': store.busy,
        'setError': store.lastError,
        'ruleSets': [
          for (final set in store.sets)
            {
              'id': _id(set),
              'name': set.name,
              'enabled': set.enabled,
              'detail':
                  '${set.isIp ? 'IP 网段' : '域名'} · ${nameVerdictLabel(set.verdict)} · ${store.files.where((f) => f.url == set.url).fold<int>(0, (n, f) => n + f.count)} 条\n${Uri.tryParse(set.url)?.host ?? ''}',
            },
        ],
      };
    }
    final r = s.namesReport;
    final live = {for (final l in s.lanesLive) l.name: l};
    return {
      if (r != null)
        'ruleStats':
            '查询 ${r.stat('questions')} · 直连 ${r.stat('direct') + r.stat('domestic')} · 隧道 ${r.stat('proxy') + r.stat('foreign')} · 拦截 ${r.stat('blocked')} · 规则 ${r.stat('rules')}',
      'ruleResult': _result,
      'packBusy': s.rulesPackBusy || _updating,
      'packSummary': s.rulesPackVersion.isEmpty
          ? '尚未下载'
          : '${s.rulesPackTotal} 条 · ${s.rulesPackVersion} · 每天检查更新',
      'packLists': [
        for (final l in kRuleLists)
          '${l.title} · ${nameVerdictLabel(l.verdict)} · ${s.rulesPackCounts[l.file] ?? l.count} 条',
      ],
      'ruleBook':
          '${s.chnrouteCount} 条 · ${s.chnrouteDate.isEmpty ? '—' : s.chnrouteDate} · 每 7 天更新 → 直连',
      'setSummary': store.sets.isEmpty
          ? '从 URL 下载域名 / IP 规则集'
          : '${store.sets.length} 个规则集 · ${store.totalRules} 条',
      'manualRules': [
        for (final rule in s.nameRules)
          if (!rule.isList) {'id': _id(rule), ...rule.toJson()},
      ],
      'recentCount': r?.recent.length,
      'recentRules': [
        if (r != null)
          for (final d in r.recent.take(40))
            {
              'name': d.name,
              'detail': [
                nameVerdictLabel(d.verdict),
                nameReasonLabel(d.verdict, d.by),
                if (d.lane.isNotEmpty) '通道 ${d.lane}',
                if (d.count > 1) '×${d.count}',
              ].join(' · '),
            },
      ],
      'ruleLanes': [
        for (final name in s.lanes.keys.toList()..sort())
          {'name': name, 'node': s.lanes[name], 'status': _status(live[name])},
      ],
      if (s.watchFlows && s.isConnected)
        'ruleFlows': [
          for (final f in s.flows)
            {
              'name':
                  '${f.proto.toUpperCase()} · ${f.app.isEmpty ? '—' : f.app} · ${f.route == 'direct' ? '直连' : '隧道'}',
              'detail':
                  '${f.host.isEmpty ? f.remote : f.host}\n↓ ${formatBytes(f.down)}   ↑ ${formatBytes(f.up)}',
              'addresses': '${f.local} ${f.remote}',
            },
        ],
    };
  }

  static String _status(LaneView? l) {
    if (l == null) return '未运行';
    if (l.problem.isNotEmpty) return l.problem;
    if (l.closed) return '关闭';
    if (l.starting) return '正在连接…';
    return [
      if (l.rttMs > 0) '${l.rttMs} ms',
      if (l.loss > 0) '丢包 ${(l.loss * 100).toStringAsFixed(1)}%',
      '连接 ${l.connections}',
    ].join(' · ');
  }

  Future<String?> handle(AppState s, String action, dynamic arg) async {
    final store = s.customSets;
    final args = arg is List ? arg : const [];
    try {
      switch (action) {
        case 'rule.watch':
          s.watchFlows = arg == true;
        case 'rule.try':
          final name = (arg as String).trim();
          if (name.isEmpty) return null;
          final id = ++_lookup;
          try {
            final (verdict, by) = await s.tryName(name);
            if (id == _lookup) {
              _result =
                  '$name → ${nameVerdictLabel(verdict)}（${nameReasonLabel(verdict, by)}）';
            }
          } catch (e) {
            if (id == _lookup) _result = '查询失败：$e';
          }
        case 'rule.update':
          if (_updating || s.rulesPackBusy) return null;
          _updating = true;
          try {
            final err = await s.refreshRulesPack();
            final book = await s.refreshRuleBook();
            if (err.isNotEmpty) return '规则包更新失败：$err';
            return book.isEmpty
                ? '规则包已更新 · ${s.rulesPackTotal} 条'
                : '国内网段更新失败：$book';
          } finally {
            _updating = false;
          }
        case 'rule.save':
        case 'rule.delete':
          final rules = [...s.nameRules];
          final i = rules.indexWhere((e) => !e.isList && _id(e) == args.first);
          if (i < 0 && args.first != -1) return '规则已变更';
          if (action == 'rule.delete') {
            if (i < 0) return null;
            rules.removeAt(i);
          } else {
            final rule = NameRule(args[1], (args[2] as String).trim(), args[3]);
            if (!NameRule.kinds.contains(rule.kind) ||
                rule.value.isEmpty ||
                RegExp(r'[,\s]').hasMatch(rule.value)) {
              return '请输入不带空格或逗号的域名或关键词';
            }
            if (!NameRule.verdicts.contains(rule.verdict) &&
                !s.lanes.containsKey(rule.verdict)) {
              return '通道不存在';
            }
            if (i < 0) {
              rules.add(rule);
            } else {
              rules[i] = rule;
            }
          }
          await s.setNameRules(rules);
        case 'rule.removeLane':
          await s.removeLane(arg as String);
        case 'rule.lane':
          final lane = (args[0] as String).trim().toLowerCase();
          final node = args[1] as String;
          if (!s.nodes.any((e) => e.name == node)) return '请先添加节点';
          if (args[2] == true) {
            if (!s.lanes.containsKey(lane)) return '通道不存在';
            if (s.lanes[lane] == node) return null;
            if (s.isConnected) {
              final error = await s.moveLane(lane, node);
              return error.isEmpty ? '通道 $lane 已切到 $node' : '切换失败：$error';
            }
          } else {
            if (!RegExp(r'^[a-z0-9_-]{1,32}$').hasMatch(lane)) {
              return '通道名限 1–32 位字母、数字、- 或 _';
            }
            if (const [
                  ...NameRule.verdicts,
                  'reject',
                  'smart',
                ].contains(lane) ||
                s.lanes.containsKey(lane)) {
              return '通道名已使用或保留';
            }
          }
          await s.setLane(lane, node);
        case 'rule.default':
          await store.setDefaultVerdict(arg as String);
        case 'rule.refresh':
        case 'rule.addSet':
          if (store.busy) return '正在更新中';
          if (action == 'rule.refresh') {
            await store.refreshAll();
          } else {
            final url = (args[0] as String).trim();
            final name = (args[1] as String).trim();
            if (!CustomRuleSet.isValidUrl(url)) return '请填写 http / https 地址';
            if (store.sets.any((set) => set.url == url)) return '这个地址已经添加过';
            if (!CustomRuleSet.behaviors.contains(args[2]) ||
                !CustomRuleSet.verdicts.contains(args[3])) {
              return '无效的规则集';
            }
            await store.add(
              CustomRuleSet(
                url: url,
                name: name.isEmpty ? CustomRuleSet.displayNameOf(url) : name,
                behavior: args[2],
                verdict: args[3],
              ),
            );
          }
          return store.lastError.isEmpty
              ? '已更新 ${store.files.length} 个规则集，共 ${store.totalRules} 条'
              : '部分规则集未更新：${store.lastError}';
        case 'rule.open':
        case 'rule.enable':
        case 'rule.removeSet':
          if (store.busy) return '正在更新中';
          final i = store.sets.indexWhere((e) => _id(e) == args.first);
          if (i < 0) return '规则集已变更';
          if (action == 'rule.removeSet') {
            await store.remove(i);
          } else if (action == 'rule.enable') {
            await store.setEnabled(i, args[1]);
          } else {
            final set = store.sets[i];
            if (!set.enabled) return '请先启用规则集';
            _all = _matches = [
              for (final e in store.entriesOf(i)) e.key,
              ...set.disabled,
            ];
            _url = set.url;
            _page = 0;
            return 'entries';
          }
        case 'rule.filter':
          final query = (arg as String).trim().toLowerCase();
          _matches = query.isEmpty
              ? _all
              : _all
                    .where((e) => e.contains(query, e.indexOf('|') + 1))
                    .toList();
          _page = 0;
        case 'rule.page':
          if (arg is int && arg >= 0 && arg * _size < _matches.length) {
            _page = arg;
          }
        case 'rule.entry':
          final i = store.sets.indexWhere((e) => e.url == _url);
          if (i < 0) return 'back';
          if (_matches.skip(_page * _size).take(_size).contains(args.first)) {
            await store.setEntryEnabled(i, args.first, args.last);
          }
      }
    } catch (e) {
      return '操作失败：$e';
    }
    return null;
  }
}
