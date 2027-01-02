import 'i18n/material.dart';
import 'reading_help.dart';

/// What a sender (or someone with the "whole trip" link) sees about each stop.
/// One word per stop; only one stop can be "On the way" (the server decides).
class StopView {
  static const green = Color(0xFF187344), red = Color(0xFFB42318), blue = Color(0xFF1656A0),
      amber = Color(0xFFB45309), grey = Color(0xFF6B7280);

  static ({String text, Color color, IconData icon}) of(String phase) => switch (phase) {
    'on_the_way' => (text: 'On the way', color: blue, icon: Icons.two_wheeler),
    'next' => (text: 'Next', color: amber, icon: Icons.radio_button_checked),
    'delivered' => (text: 'Delivered', color: green, icon: Icons.check_circle),
    'not_available' => (text: 'Not available', color: red, icon: Icons.person_off_outlined),
    'second_try' => (text: 'Not available · second try is next', color: amber, icon: Icons.replay),
    'returning' => (text: 'Returning', color: red, icon: Icons.assignment_return_outlined),
    'handed_back' => (text: 'Returning · please confirm', color: amber, icon: Icons.assignment_return_outlined),
    'returned' => (text: 'Returned', color: red, icon: Icons.assignment_turned_in_outlined),
    'cancelled' => (text: 'Cancelled', color: grey, icon: Icons.cancel_outlined),
    _ => (text: 'Waiting', color: grey, icon: Icons.schedule),
  };

  static bool ended(String phase) => const ['delivered', 'returned', 'cancelled'].contains(phase);

  /// The area rather than a road name.
  static String area(String? label) {
    final parts = (label ?? '').split(',').map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '';
    final road = RegExp(r'\b(street|road|highway|avenue|lane|drive|junction)\b', caseSensitive: false);
    return parts.length > 1 && road.hasMatch(parts.first) ? parts[1] : parts.first;
  }

  static String time(Object? iso) {
    final t = DateTime.tryParse('${iso ?? ''}')?.toLocal();
    return t == null ? '' : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }
}

/// All stops in order: number, name, area and status.
class StopsList extends StatelessWidget {
  const StopsList({super.key, required this.stops, this.onTap});
  /// Rows with 'stop', 'name' (or 'recipient_name'), 'label', 'phase' and the times.
  final List<Map<String, dynamic>> stops;
  /// Dispatch: opens one drop-off.
  final ValueChanged<Map<String, dynamic>>? onTap;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    for (final s in stops) _row(context, s),
  ]);

  Widget _row(BuildContext context, Map<String, dynamic> s) {
    final phase = '${s['phase'] ?? ''}';
    final view = StopView.of(phase);
    final at = StopView.time(phase == 'delivered' ? s['delivered_at'] : phase == 'returned' ? s['returned_at'] : null);
    final second = s['second_try'] == true && phase == 'on_the_way';
    final now = phase == 'on_the_way';
    final row = Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: now ? const Color(0x141656A0) : null,
        borderRadius: BorderRadius.circular(10)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CircleAvatar(radius: 14, backgroundColor: view.color,
          child: Text('${s['stop'] ?? ''}', style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold))),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(nameFor(s['name'] ?? s['recipient_name']), style: TextStyle(fontSize: 16, fontWeight: now ? FontWeight.w800 : FontWeight.w600)),
          Text(StopView.area('${s['label'] ?? ''}'), style: Theme.of(context).textTheme.bodySmall),
        ])),
        const SizedBox(width: 8),
        Flexible(child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(view.icon, size: 16, color: view.color),
            const SizedBox(width: 4),
            Flexible(child: Text(second ? 'On the way · second try' : view.text, textAlign: TextAlign.end,
              style: TextStyle(color: view.color, fontWeight: FontWeight.w700))),
          ]),
          if (at.isNotEmpty) Text(at, style: Theme.of(context).textTheme.bodySmall),
        ])),
        if (onTap != null) const Icon(Icons.chevron_right, size: 20),
      ]),
    );
    return onTap == null ? row : InkWell(borderRadius: BorderRadius.circular(10), onTap: () => onTap!(s), child: row);
  }
}
