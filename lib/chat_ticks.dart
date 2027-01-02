import 'i18n/material.dart';

/// The app is really on the screen. A chat that is open behind another app must not say "read".
bool get appInFront {
  final state = WidgetsBinding.instance.lifecycleState;
  return state != AppLifecycleState.paused && state != AppLifecycleState.hidden && state != AppLifecycleState.detached;
}

/// Time and ticks of an own message: one tick = sent, two = on the other phone, two light blue = read.
/// [tick] comes from the server (1, 2, 3); without it (older server) only the time is shown.
class MessageTicks extends StatelessWidget {
  const MessageTicks({super.key, required this.time, required this.tick});
  final String time;
  final Object? tick;

  @override
  Widget build(BuildContext context) {
    final n = tick is num ? (tick as num).toInt() : 0;
    return Container(
      margin: const EdgeInsets.only(top: 3),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      // Dark behind the ticks: grey and light blue could not be seen on the orange message.
      decoration: BoxDecoration(color: const Color(0xFF1B2A4A), borderRadius: BorderRadius.circular(9)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        PlainText(time, style: const TextStyle(fontSize: 11, color: Color(0xFFFFFFFF))),
        if (n > 0) ...[
          const SizedBox(width: 4),
          Icon(n == 1 ? Icons.done : Icons.done_all, size: 16,
            color: n >= 3 ? const Color(0xFF5CCBFF) : const Color(0xFFC3CAD6),
            semanticLabel: tr(n == 1 ? 'Message sent' : n == 2 ? 'Message delivered' : 'Message read')),
        ],
      ]),
    );
  }
}
