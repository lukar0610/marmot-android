import 'package:flutter/services.dart';

import 'app_state.dart';
import 'models.dart';

class NodeDetailsBridge {
  // AppState can publish unrelated snapshots while a request is in flight.
  // Only advance the acknowledgement once the operation actually finishes.
  int _revision = 0;
  bool _busy = false;

  Map<String, Object?> read(AppState s, String route, int? editIndex) {
    final node = route == 'edit' ? _existing(s, editIndex) : null;
    return {
      'nodeDetails': {
        'revision': _revision,
        'busy': _busy,
        if (route == 'sub') ...{
          'saved': s.subUrl.isNotEmpty,
          'updated': s.subUpdated,
          'count': s.subNodes.length,
          'total': s.nodes.length,
        },
        if (route == 'edit') 'missing': node == null,
        if (node != null) ...{
          'name': node.name,
          'server': node.server,
          'hasKey': node.password.isNotEmpty,
          'hop': node.hop,
          'sni': node.sni,
          'tun': node.tunAddr,
          'chrome': node.look.isNotEmpty,
          'obfs': !node.obfs
              ? 'none'
              : node.obfsPrefix == 'tls'
              ? 'tls'
              : 'quic',
          'transport': node.transport,
          'paths': node.paths.clamp(1, 8),
        },
      },
    };
  }

  NodeConfig? _existing(AppState s, int? i) =>
      i != null && i >= 0 && i < s.nodes.length ? s.nodes[i] : null;

  Future<String?> handle(
    AppState s,
    String action,
    dynamic arg,
    int? editIndex,
  ) async {
    if (_busy) return '操作进行中，请稍候';
    _busy = true;
    try {
      switch (action) {
        case 'node.subscribe':
          final url = (arg as String).trim();
          final error = await s.updateSubscription(url.isEmpty ? null : url);
          return error.isEmpty ? '已更新：${s.subNodes.length} 个节点来自订阅' : error;
        case 'node.copySubscription':
          if (s.subUrl.isEmpty) return '还没有保存订阅链接';
          await Clipboard.setData(ClipboardData(text: s.subUrl));
          return '已复制订阅链接，请妥善保管';
        case 'node.import':
          final data = arg as Map;
          final node = NodeConfig.fromLink(data['link'] as String);
          if (node == null || !_validServer(node.server)) {
            return '无效的 tsubasa:// 链接，请检查主机与端口';
          }
          final name = (data['name'] as String).trim();
          await s.addNode(name.isEmpty ? node : node.copyWith(name: name));
          return 'back';
        case 'node.add':
          return await _save(s, arg as Map, null);
        case 'node.edit':
          if (_existing(s, editIndex) == null) return '节点已不存在，请返回节点列表';
          return await _save(s, arg as Map, editIndex);
        default:
          throw UnsupportedError(action);
      }
    } finally {
      _busy = false;
      _revision++;
    }
  }

  bool _validServer(String server) {
    final match = RegExp(r'^(\[[^\s\[\]@/?#]+\]|[^\s:\[\]@/?#]+):(\d{1,5})$')
        .firstMatch(server);
    if (match == null) return false;
    final port = int.parse(match[2]!);
    return port >= 1 && port <= 65535;
  }

  Future<String> _save(AppState s, Map data, int? index) async {
    String text(String key) => (data[key] as String).trim();
    final server = text('server');
    if (!_validServer(server)) return '服务器地址必须为 主机:端口（1–65535）';
    final original = index == null
        ? const NodeConfig(name: '', server: '', password: '')
        : s.nodes[index];
    final password = text('password');
    if (password.isEmpty && original.password.isEmpty) return '请先填写连接密钥';
    final chrome = data['chrome'] as bool;
    final sni = text('sni');
    if (chrome && sni.isEmpty) return 'Chrome 握手需要填写域名（SNI）';
    final transport = text('transport');
    final obfs = text('obfs');
    final name = text('name');
    final node = original.copyWith(
      name: name.isEmpty ? server.substring(0, server.lastIndexOf(':')) : name,
      server: server,
      password: password.isEmpty ? null : password,
      tunAddr: text('tun'),
      obfs: !chrome && obfs != 'none',
      obfsPrefix: obfs == 'tls' ? 'tls' : 'none',
      paths: (data['paths'] as int).clamp(1, 8),
      transport: transport,
      hop: text('hop'),
      sni: sni,
      look: !chrome
          ? ''
          : transport == 'tcp'
          ? 'tls'
          : 'quic',
    );
    if (node.hop.isNotEmpty && node.hopRange == null) {
      return '端口跳跃范围应为 起始端口-结束端口（如 15000-15999）';
    }
    if (index == null) {
      await s.addNode(node);
    } else {
      await s.updateNode(index, node);
    }
    return 'back';
  }
}
