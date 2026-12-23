import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design.dart';

class ShellStyle {
  static const channel = MethodChannel('marmot/shell');
  static const _key = 'shellStyle';
  static final current = ValueNotifier<String>('classic');
  static bool liquidGlass = false;
  static int sdk = 0;

  static Map<String, String> get choices => {
    'material': 'Material 3 Expressive',
    if (sdk >= 31) 'color': 'ColorOS 17 · COUI',
    'hyper': 'HyperOS 4 · Miuix',
    'classic': '经典 Flutter',
  };

  static double get cardRadius => switch (current.value) {
    'color' => 24,
    'hyper' => 18,
    _ => 26,
  };

  static Future<void> initialize(SharedPreferences prefs) async {
    sdk = 0;
    current.value = 'classic';
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      sdk = await channel.invokeMethod<int>('sdk') ?? 0;
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
    if (sdk == 0) return;
    final saved = prefs.getString(_key);
    // The old glass skin used the design token (including its explicit off).
    liquidGlass =
        prefs.getBool('composeLiquidGlass') ??
        (saved == 'glass' && Design.instance.tokens.glass);
    if (const {'mochi', 'glass', 'gramophone'}.contains(saved)) {
      await prefs.setBool('composeLiquidGlass', liquidGlass);
      await prefs.setString(_key, 'material');
    }
    current.value = choices.containsKey(saved) ? saved! : 'material';
  }

  static Future<void> setLiquidGlass(bool enabled) async {
    liquidGlass = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('composeLiquidGlass', enabled);
  }

  static Future<void> select(String id) async {
    if (!choices.containsKey(id) || sdk == 0) return;
    current.value = id;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, id);
  }

  static Future<void> choose(BuildContext context) async {
    final id = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final option in choices.entries)
              ListTile(
                title: Text(option.value),
                selected: current.value == option.key,
                onTap: () => Navigator.pop(context, option.key),
              ),
          ],
        ),
      ),
    );
    if (id != null) await select(id);
  }
}
