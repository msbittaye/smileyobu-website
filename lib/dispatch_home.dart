import 'dart:async';

import 'package:flutter/material.dart';

import 'deletion_requests_page.dart';
import 'dispatch_food.dart';
import 'dispatch_hours.dart';
import 'dispatch_documents.dart';
import 'dispatch_inbox.dart';
import 'dispatch_live_map.dart';
import 'dispatch_riders.dart';
import 'dispatch_statistics.dart';
import 'rider_admin.dart' show RiderApplicationsTab;
import 'signups_page.dart';
import 'supabase/spectrum_supabase.dart';
import 'whatsapp_booking.dart';

/// What waits for Dispatch: support, applications, sign-ups, reports, deletions.
class DispatchCounts {
  static final ValueNotifier<Map<String, int>> values = ValueNotifier(const {});
  static Future<void> load() async {
    try {
      final r = await SpectrumSupabase.client.rpc('dispatch_inbox_counts');
      if (r is Map) values.value = {for (final e in r.entries) if (e.value is num) '${e.key}': (e.value as num).toInt()};
    } catch (_) {/* the pages explain it */}
  }
}

/// Asks for the numbers again while the Overview is there.
class DispatchCountsBuilder extends StatefulWidget {
  const DispatchCountsBuilder({super.key, required this.builder});
  final Widget Function(BuildContext context, int Function(String key) count) builder;
  @override
  State<DispatchCountsBuilder> createState() => _DispatchCountsBuilderState();
}

class _DispatchCountsBuilderState extends State<DispatchCountsBuilder> {
  Timer? timer;

  @override
  void initState() {
    super.initState();
    DispatchCounts.load();
    timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.paused) DispatchCounts.load();
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Map<String, int>>(
    valueListenable: DispatchCounts.values, builder: (context, v, _) => widget.builder(context, (key) => v[key] ?? 0));
}

Future<void> openDispatchPage(BuildContext context, Widget page) async {
  await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
  await DispatchCounts.load();
}

/// All rider applications: sent in the app and on the website.
class RiderApplicationsPage extends StatelessWidget {
  const RiderApplicationsPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Rider applications')), body: const RiderApplicationsTab());
}

class DispatchHeading extends StatelessWidget {
  const DispatchHeading(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.fromLTRB(2, 18, 2, 8),
    child: Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)));
}

/// One thing that somebody has to do now.
class ToDoItem {
  const ToDoItem(this.icon, this.text, this.open);
  final IconData icon;
  final String text;
  final VoidCallback open;
}

/// "To do now": only what really waits. Nothing there = nothing to do.
class DispatchToDo extends StatelessWidget {
  const DispatchToDo({super.key, required this.bookings, required this.count});
  final List<ToDoItem> bookings;
  final int Function(String key) count;

  static String _n(int n, String one, String many) => n == 1 ? '1 $one' : '$n $many';

  @override
  Widget build(BuildContext context) {
    void go(Widget page) => openDispatchPage(context, page);
    final items = <ToDoItem>[
      ...bookings,
      if (count('support') > 0) ToDoItem(Icons.support_agent,
        _n(count('support'), 'person waits for an answer from support', 'people wait for an answer from support'),
        () => go(const SupportInboxPage())),
      if (count('applications') > 0) ToDoItem(Icons.assignment_ind_outlined,
        _n(count('applications'), 'rider application to check (app)', 'rider applications to check (app)'),
        () => go(const RiderApplicationsPage())),
      if (count('vehicle_requests') > 0) ToDoItem(Icons.pedal_bike,
        _n(count('vehicle_requests'), 'rider wants to change the vehicle', 'riders want to change the vehicle'),
        () => go(const VehicleRequestsPage())),
      if (count('restaurant_changes') > 0) ToDoItem(Icons.restaurant,
        _n(count('restaurant_changes'), 'restaurant has a new name or place to check', 'restaurants have a new name or place to check'),
        () => go(const DispatchFoodPage())),
      if (count('documents') > 0) ToDoItem(Icons.badge_outlined,
        _n(count('documents'), 'new document of a rider to check', 'new documents of riders to check'),
        () => go(const DispatchDocumentsPage())),
      if (count('website_riders') > 0) ToDoItem(Icons.two_wheeler,
        _n(count('website_riders'), 'rider from the website not contacted yet', 'riders from the website not contacted yet'),
        () => go(const SignupsPage())),
      if (count('reports') > 0) ToDoItem(Icons.flag_outlined,
        _n(count('reports'), 'report about a person', 'reports about people'), () => go(const ChatReportsPage())),
      if (count('deletions') > 0) ToDoItem(Icons.person_remove_outlined,
        _n(count('deletions'), 'account to delete', 'accounts to delete'), () => go(const DeletionRequestsPage())),
    ];
    if (items.isEmpty && DispatchCounts.values.value.isEmpty) return const Text('Looking…'); // not asked yet
    if (items.isEmpty) {
      return const Card(color: Color(0xFFD9F3E3), child: ListTile(
        leading: Icon(Icons.check_circle_outline, color: Color(0xFF187344)),
        title: Text('Nothing is waiting. Well done!', style: TextStyle(color: Color(0xFF187344), fontWeight: FontWeight.w600))));
    }
    return Card(color: const Color(0xFFFFF1B8), child: Column(children: [
      for (final i in items) ListTile(
        leading: Icon(i.icon, color: const Color(0xFF806000)),
        title: Text(i.text, style: const TextStyle(color: Color(0xFF3D2E00), fontWeight: FontWeight.w600)),
        trailing: const Icon(Icons.chevron_right, color: Color(0xFF806000)),
        onTap: i.open),
    ]));
  }
}

/// Every other page of Dispatch, always in the same place.
class DispatchMenu extends StatelessWidget {
  const DispatchMenu({super.key, required this.count});
  final int Function(String key) count;

  @override
  Widget build(BuildContext context) {
    Widget row(IconData icon, String title, Widget page, [int n = 0]) => ListTile(
      leading: Icon(icon), title: Text(title),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (n > 0) Badge(label: Text('$n')),
        const SizedBox(width: 6),
        const Icon(Icons.chevron_right),
      ]),
      onTap: () => openDispatchPage(context, page));
    return Card(child: Column(children: [
      row(Icons.map_outlined, 'Live map', const DispatchLiveMapPage()),
      row(Icons.restaurant, 'Restaurants', const DispatchFoodPage(), count('restaurant_changes')),
      row(Icons.schedule, 'Opening hours', const DispatchHoursPage()),
      row(Icons.support_agent, 'Support messages', const SupportInboxPage(), count('support')),
      row(Icons.list_alt, 'Bookings made for customers', const DeskBookingsPage()),
      row(Icons.assignment_ind_outlined, 'Rider applications', const RiderApplicationsPage(),
        count('applications') + count('website_riders')),
      row(Icons.badge_outlined, 'Riders’ documents', const DispatchDocumentsPage(), count('documents')),
      row(Icons.pedal_bike, 'Change of vehicle', const VehicleRequestsPage(), count('vehicle_requests')),
      row(Icons.person_off_outlined, 'Riders who have stopped', const FormerRidersPage()),
      row(Icons.notifications_active_outlined, 'Get notified (website)', const SignupsPage(initialTab: 1)),
      row(Icons.bar_chart, 'Statistics', const DispatchStatisticsPage()),
      row(Icons.flag_outlined, 'Reports about people', const ChatReportsPage(), count('reports')),
      row(Icons.person_remove_outlined, 'Account deletion', const DeletionRequestsPage(), count('deletions')),
    ]));
  }
}
