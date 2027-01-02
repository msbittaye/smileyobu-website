import 'dart:async';

import 'package:flutter/widgets.dart';

/// Keeps the app from asking the server too often.
///
/// Several screens look at the same delivery every few seconds. When the server is slow for a
/// moment, those questions pile up and make it slower still, and a rider's "Delivered" has to wait
/// behind them. So:
///  * the same question is asked once, and everybody who asks gets that answer;
///  * while a rider or customer action is being saved, the screens keep the last answer;
///  * while the server is slow, the screens ask less often;
///  * while the app is in the background, the screens do not ask at all.
class ServerPace {
  static final Map<String, Future<Map<String, dynamic>>> _running = {};
  static final Map<String, Map<String, dynamic>> _last = {};
  static final Map<String, DateTime> _asked = {};
  static const _fresh = Duration(seconds: 3);
  static const _slowAnswer = Duration(milliseconds: 2500);

  /// Extra time between two questions while the server is slow.
  static Duration _gap = Duration.zero;

  /// Counts the finished actions: an answer asked for before an action is out of date after it.
  static int _version = 0;
  static int _actions = 0;
  static DateTime? _actionSince;

  /// An action is being saved now (at most one minute, so a lost answer never stops the screens).
  static bool get saving => _actions > 0 && _actionSince != null &&
      DateTime.now().difference(_actionSince!) < const Duration(minutes: 1);

  static bool get _away {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == AppLifecycleState.paused || state == AppLifecycleState.hidden;
  }

  /// A question that screens repeat by themselves.
  static Future<Map<String, dynamic>> read(String key, Future<Map<String, dynamic>> Function() ask) async {
    final last = _last[key], asked = _asked[key];
    if (last != null && asked != null) {
      final age = DateTime.now().difference(asked);
      if (_away || saving || age < _fresh || age < _gap) return Map<String, dynamic>.from(last);
    }
    final running = _running[key];
    if (running != null) return Map<String, dynamic>.from(await running);
    final question = _ask(key, ask);
    _running[key] = question;
    try {
      return Map<String, dynamic>.from(await question);
    } finally {
      if (identical(_running[key], question)) _running.remove(key);
    }
  }

  static Future<Map<String, dynamic>> _ask(String key, Future<Map<String, dynamic>> Function() ask) async {
    for (var round = 1; ; round++) {
      final version = _version;
      final start = DateTime.now();
      _asked[key] = start;
      final Map<String, dynamic> answer;
      try {
        answer = await ask();
      } catch (_) {
        _slower();
        rethrow;
      }
      if (DateTime.now().difference(start) > _slowAnswer) {
        _slower();
      } else {
        _gap = Duration.zero;
      }
      // Something was saved meanwhile: ask once more, so that no old state comes back on the screen.
      if (version != _version && round == 1) continue;
      if (_last.length > 60) { _last.clear(); _asked.clear(); }
      _last[key] = answer;
      return answer;
    }
  }

  static void _slower() {
    final next = _gap.inSeconds == 0 ? 10 : _gap.inSeconds * 2;
    _gap = Duration(seconds: next > 40 ? 40 : next);
  }

  /// Something the person does (delivered, cash received, cancel …): goes first.
  static Future<T> act<T>(Future<T> Function() action) async {
    _actions++;
    _actionSince = DateTime.now();
    try {
      return await action();
    } finally {
      _actions--;
      forget();
    }
  }

  /// The next question goes to the server again.
  static void forget() {
    _version++;
    _last.clear();
    _asked.clear();
  }
}
