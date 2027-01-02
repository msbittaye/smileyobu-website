import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'finance_widgets.dart' show gmd;
import 'food_order_page.dart' show FoodPicture;
import 'food_server.dart';
import 'info_button.dart';
import 'restaurant_edit.dart';
import 'restaurant_page.dart';
import 'supabase/dispatch_server.dart';

/// Dispatch: restaurants, menus, the people who answer orders, and what SmileYobu owes them (SQL 079).
class DispatchFoodPage extends StatefulWidget {
  const DispatchFoodPage({super.key});
  @override
  State<DispatchFoodPage> createState() => _DispatchFoodPageState();
}

class _DispatchFoodPageState extends State<DispatchFoodPage> {
  Map<String, dynamic>? data;
  String? error;

  @override
  void initState() {
    super.initState();
    _run('dispatch_food');
  }

  Future<void> _run(String name, [Map<String, dynamic> params = const {}]) async {
    try {
      final r = await FoodServer.call(name, params);
      if (mounted) setState(() { data = r; error = null; });
    } catch (e) {
      if (!mounted) return;
      if (data == null) setState(() => error = DispatchServer.friendly(e));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    }
  }

  Future<void> _open(Widget page) async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
    await _run('dispatch_food');
  }

  Future<void> _everyone(bool on) async {
    final yes = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
      title: Text(on ? 'Show food to all customers?' : 'Hide food again?'),
      content: Text(on ? 'Every customer then sees "Order food". The restaurants must be ready and their menus right.' : 'Only the team and the restaurants still see it.'),
      actions: [TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('No')), FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Yes'))]));
    if (yes == true && mounted) await _run('admin_food_everyone', {'p_on': on});
  }

  Future<void> _person(Map<String, dynamic> r) async {
    final box = TextEditingController();
    final who = await showDialog<String>(context: context, builder: (d) => AlertDialog(
      title: const Text('Owner of the restaurant'),
      content: TextField(controller: box, autofocus: true, decoration: const InputDecoration(labelText: 'Email or phone number of the account', border: OutlineInputBorder())),
      actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, box.text.trim()), child: const Text('Add'))]));
    if (who == null || who.isEmpty || !mounted) return;
    await _change('dispatch_restaurant_person', {'p_restaurant': r['id'], 'p_who': who, 'p_add': true});
  }

  Future<void> _change(String name, Map<String, dynamic> params) async {
    try {
      await FoodServer.call(name, params);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    }
    await _run('dispatch_food');
  }

  Future<void> _pay(Map<String, dynamic> r) async {
    final amount = TextEditingController(text: '${r['owed']}'), how = TextEditingController(text: 'Wave'), ref = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
      title: Text('Paid to ${r['name']}'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Send the money first. Then write it down here.'), const SizedBox(height: 12),
        TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Amount (D)', border: OutlineInputBorder())),
        const SizedBox(height: 10), TextField(controller: how, decoration: const InputDecoration(labelText: 'How (Wave, bank, cash)', border: OutlineInputBorder())),
        const SizedBox(height: 10), TextField(controller: ref, decoration: const InputDecoration(labelText: 'Reference (optional)', border: OutlineInputBorder())),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Save'))]));
    final sum = num.tryParse(amount.text.trim());
    if (ok == true && sum != null && mounted) await _run('admin_pay_restaurant', {'p_restaurant': r['id'], 'p_amount': sum, 'p_method': how.text, 'p_reference': ref.text});
  }

  @override
  Widget build(BuildContext context) {
    final everyone = (data?['settings'] as Map?)?['everyone'] == true;
    return Scaffold(
      appBar: AppBar(title: const Text('Restaurants'), actions: const [InfoButton(
        'A customer orders and pays. The restaurant accepts within 10 minutes, otherwise the money goes back. '
        'The rider is asked about 15 minutes before the food is ready. '
        'The owner changes menu, prices, pictures, hours and phone himself, and adds his helpers. '
        'Only a new name or a new place on the map waits for your approval. '
        'Example pictures are only for testing: customers do not see them once food is open for everyone. Nobody added to a restaurant: then Dispatch gets its orders.', title: 'Restaurants')]),
      floatingActionButton: FloatingActionButton.extended(onPressed: () => _open(const RestaurantEditPage(team: true)), icon: const Icon(Icons.add), label: const Text('New restaurant')),
      body: data == null ? Center(child: error == null ? const CircularProgressIndicator() : Text(error!)) : RefreshIndicator(onRefresh: () => _run('dispatch_food'),
        child: ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 96), children: [
          Card(child: SwitchListTile(value: everyone, onChanged: _everyone, title: const Text('All customers see “Order food”', style: TextStyle(fontWeight: FontWeight.bold)),
            subtitle: Text(everyone ? 'On' : 'Off: only the team and the restaurants see it'))),
          for (final r in FoodServer.list(data?['restaurants'])) Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [FoodPicture(path: r['photo'], size: 56), const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${r['name']}', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
                Text('${r['area']} · ${r['opens']} – ${r['closes']} · ${r['items']} dishes'),
                if (((r['samples'] as num?) ?? 0) > 0) Text('${r['samples']} example pictures'),
                Text(r['active'] != true ? 'Hidden' : r['open_now'] == true ? 'Open now' : 'Closed now'),
              ]))]),
            if (r['pending'] case final Map p?) Card(color: const Color(0xFFFFF1B8), child: Padding(padding: const EdgeInsets.all(12), child: DefaultTextStyle.merge(
              style: const TextStyle(color: Color(0xFF3D2E00), fontWeight: FontWeight.w600), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Text('The owner wants to change:'),
                if (p['name'] != null) Text('Name: ${r['name']} → ${p['name']}'),
                if (p['lat'] != null) Row(children: [Expanded(child: Text(r['lat'] == null ? 'First place on the map' : 'New place on the map')),
                  OutlinedButton.icon(onPressed: () => launchUrl(Uri.parse('https://www.google.com/maps/search/?api=1&query=${p['lat']},${p['lng']}'), mode: LaunchMode.externalApplication),
                    icon: const Icon(Icons.map_outlined), label: const Text('Look'))]),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(child: OutlinedButton(onPressed: () => _change('dispatch_restaurant_change', {'p_restaurant': r['id'], 'p_at': p['at'], 'p_ok': false}), child: const Text('Reject'))),
                  const SizedBox(width: 10),
                  Expanded(child: FilledButton(onPressed: () => _change('dispatch_restaurant_change', {'p_restaurant': r['id'], 'p_at': p['at'], 'p_ok': true}), child: const Text('Approve'))),
                ]),
              ])))),
            if (r['lat'] == null) Card(color: const Color(0xFFFFF1B8), child: ListTile(leading: const Icon(Icons.place_outlined, color: Color(0xFF806000)),
              title: const Text('The place on the map is missing. Customers cannot order yet.', style: TextStyle(color: Color(0xFF3D2E00), fontWeight: FontWeight.w600)),
              onTap: () => _open(RestaurantEditPage(restaurant: r, team: true)))),
            const SizedBox(height: 8),
            for (final s in FoodServer.list(r['staff'])) ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.person_outline),
              title: Text('${s['name'] ?? s['email']}'), subtitle: Text('${s['owner'] == true ? 'Owner' : 'Helper'} · ${s['email']}'),
              trailing: IconButton(tooltip: 'Remove', icon: const Icon(Icons.close), onPressed: () => _change('dispatch_restaurant_person', {'p_restaurant': r['id'], 'p_who': s['user_id'], 'p_add': false}))),
            if (FoodServer.list(r['staff']).isEmpty) const Text('Nobody added: Dispatch answers the orders.'),
            Row(children: [Expanded(child: Text('We owe ${gmd((r['owed'] as num?) ?? 0)}', style: const TextStyle(fontWeight: FontWeight.bold))),
              if (((r['owed'] as num?) ?? 0) > 0) TextButton(onPressed: () => _pay(r), child: const Text('Paid'))]),
            Wrap(spacing: 8, runSpacing: 4, children: [
              FilledButton.icon(onPressed: () => _open(Scaffold(appBar: AppBar(title: const Text('Orders')), body: RestaurantPage(only: r))), icon: const Icon(Icons.receipt_long_outlined), label: const Text('Orders')),
              OutlinedButton.icon(onPressed: () => _open(RestaurantMenuPage(restaurant: r)), icon: const Icon(Icons.menu_book_outlined), label: const Text('Menu')),
              OutlinedButton.icon(onPressed: () => _open(RestaurantEditPage(restaurant: r, team: true)), icon: const Icon(Icons.edit_outlined), label: const Text('Change')),
              OutlinedButton.icon(onPressed: () => _person(r), icon: const Icon(Icons.person_add_alt), label: const Text('Add the owner')),
            ]),
          ]))),
        ])));
  }
}
