import 'models.dart';

// Older versions persisted only a list of labels. A repeated label cannot
// tell us which row was imported, so preserve ambiguous rows as local nodes.
void migrateSubscriptionNames(List<NodeConfig> nodes, List<String> labels) {
  if (labels.isEmpty || nodes.any((n) => n.subscriptionName != null)) return;
  final unique = <String, int>{};
  for (var i = 0; i < nodes.length; i++) {
    unique.update(nodes[i].name, (_) => -1, ifAbsent: () => i);
  }
  for (final name in labels) {
    final i = unique[name] ?? -1;
    if (i >= 0) nodes[i] = nodes[i].copyWith(subscriptionName: name);
  }
}

// Update subscribed rows in place so a provider reorder cannot undo a drag
// or change the active exit. Manual nodes are never matched by their names.
({List<NodeConfig> nodes, int active}) mergeSubscription(
  List<NodeConfig> current,
  int active,
  List<NodeConfig> incoming,
) {
  final pending = <String, NodeConfig>{};
  for (final node in incoming) {
    pending.putIfAbsent(node.name, () => node);
  }
  final used = {
    for (final n in current)
      if (n.subscriptionName == null) n.name,
  };
  final result = <NodeConfig>[];
  var selected = 0;
  NodeConfig imported(NodeConfig node, String label) {
    var name = label;
    for (var i = 2; !used.add(name); i++) {
      name = '$label ($i)';
    }
    return node.copyWith(name: name, subscriptionName: node.name);
  }

  for (var i = 0; i < current.length; i++) {
    final previous = current[i];
    final source = previous.subscriptionName;
    if (source == null) {
      result.add(previous);
    } else {
      final next = pending.remove(source);
      if (next == null) continue;
      result.add(imported(next, previous.name));
    }
    if (i == active) selected = result.length - 1;
  }
  for (final node in pending.values) {
    result.add(imported(node, node.name));
  }
  return (nodes: result, active: selected);
}
