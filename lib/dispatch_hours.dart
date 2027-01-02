import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'info_button.dart';
import 'service_hours.dart';
import 'supabase/dispatch_server.dart';

/// Dispatch: opening hours, open day and night, or closed for a while (SQL 076).
class DispatchHoursPage extends StatefulWidget {
  const DispatchHoursPage({super.key});
  @override
  State<DispatchHoursPage> createState() => _DispatchHoursPageState();
}

class _DispatchHoursPageState extends State<DispatchHoursPage> {
  bool busy = true;

  @override
  void initState() {
    super.initState();
    ServiceHours.load().then((_) { if (mounted) setState(() => busy = false); });
  }

  Future<void> _save({int? opens, int? closes, bool? always, DateTime? until, bool reopen = false}) async {
    final h = ServiceHours.now.value;
    final keep = reopen ? null : until ?? (h.closedUntil != null && h.closedUntil!.isAfter(DateTime.now()) ? h.closedUntil : null);
    setState(() => busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final r = await Supabase.instance.client.rpc('dispatch_set_hours', params: {
        'p_opens': ServiceHours.clock(opens ?? h.opens), 'p_closes': ServiceHours.clock(closes ?? h.closes),
        'p_always': always ?? h.always, 'p_closed_until': keep?.toUtc().toIso8601String()});
      if (r is Map) ServiceHours.now.value = ServiceHours.read(r);
      messenger.showSnackBar(const SnackBar(content: Text('Saved')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    }
    if (mounted) setState(() => busy = false);
  }

  Future<int?> _time(int minutes, String title) async {
    final t = await showTimePicker(context: context, helpText: title,
      initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60));
    return t == null ? null : t.hour * 60 + t.minute;
  }

  Future<void> _close() async {
    final now = DateTime.now();
    final day = await showDatePicker(context: context, helpText: 'Closed until which day?', initialDate: now,
      firstDate: DateTime(now.year, now.month, now.day), lastDate: now.add(const Duration(days: 30)));
    if (day == null || !mounted) return;
    final time = await _time(ServiceHours.now.value.opens, 'Open again at');
    if (time == null || !mounted) return;
    final until = DateTime.utc(day.year, day.month, day.day).add(Duration(minutes: time)); // time of The Gambia
    final sure = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
      title: const Text('Close SmileYobu now?'),
      content: Text('Customers cannot ask for a rider until ${_day(until)}. Deliveries on the way are finished.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('No')),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Yes, close now')),
      ]));
    if (sure == true && mounted) await _save(until: until);
  }

  static String _day(DateTime t) => '${'${t.day}'.padLeft(2, '0')}/${'${t.month}'.padLeft(2, '0')}/${t.year} '
      '${ServiceHours.clock(t.hour * 60 + t.minute)}';

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ServiceHours>(valueListenable: ServiceHours.now, builder: (_, h, __) {
    final open = h.isOpen();
    final closed = h.closedUntil != null && h.closedUntil!.isAfter(DateTime.now());
    return Scaffold(
      appBar: AppBar(title: const Text('Opening hours'), actions: const [InfoButton(
        'While SmileYobu is closed, customers can only book for later. A delivery that has started is always finished, '
        'and Dispatch can still book for a customer. Riders are not asked for bookings for later before we open.',
        title: 'Opening hours')]),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        if (busy) const LinearProgressIndicator(),
        Card(color: open ? const Color(0xFFD9F3E3) : const Color(0xFF1B2A4A), child: ListTile(
          leading: Icon(open ? Icons.wb_sunny_outlined : Icons.nightlight_round, color: open ? const Color(0xFF187344) : const Color(0xFFF59E0B)),
          title: Text(open ? 'Open now' : 'Closed now. We open at ${h.whenOpen()}.',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: open ? const Color(0xFF187344) : Colors.white)))),
        const SizedBox(height: 8),
        Card(child: Column(children: [
          ListTile(leading: const Icon(Icons.login), title: const Text('Opens at'), enabled: !busy && !h.always,
            trailing: Text(ServiceHours.clock(h.opens), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            onTap: () async {
              final t = await _time(h.opens, 'Opens at');
              if (t != null && mounted) await _save(opens: t);
            }),
          ListTile(leading: const Icon(Icons.logout), title: const Text('Closes at'), enabled: !busy && !h.always,
            subtitle: h.closes < h.opens ? const Text('the next day') : null,
            trailing: Text(ServiceHours.clock(h.closes), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            onTap: () async {
              final t = await _time(h.closes, 'Closes at');
              if (t != null && mounted) await _save(closes: t);
            }),
          SwitchListTile(secondary: const Icon(Icons.all_inclusive), title: const Text('Open day and night'),
            value: h.always, onChanged: busy ? null : (v) => _save(always: v)),
        ])),
        const SizedBox(height: 16),
        if (closed) FilledButton.icon(onPressed: busy ? null : () => _save(reopen: true),
          icon: const Icon(Icons.wb_sunny_outlined), label: Text('Open again now (closed until ${_day(h.closedUntil!)})'))
        else OutlinedButton.icon(onPressed: busy ? null : _close,
          icon: const Icon(Icons.nightlight_round), label: const Text('Close for a while')),
      ]));
  });
}
