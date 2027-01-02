import 'dart:io' show Platform;

import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'i18n/material.dart';

/// "There is a new version of SmileYobu": a friendly card on Home, never forced.
/// The newest number is set on the server after the store has published it (SQL 063).
/// "Later" hides the card for three days.
class UpdateNotice extends StatefulWidget {
  const UpdateNotice({super.key});
  @override
  State<UpdateNotice> createState() => _UpdateNoticeState();
}

class _UpdateNoticeState extends State<UpdateNotice> with WidgetsBindingObserver {
  int? newest;
  String url = '';
  DateTime? _asked;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  static String _key(int build) => 'smileyobu_update_later_$build';

  Future<void> _check() async {
    // At most once an hour.
    final last = _asked;
    if (last != null && DateTime.now().difference(last).inMinutes < 60) return;
    _asked = DateTime.now();
    try {
      final mine = int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0;
      final answer = await Supabase.instance.client.rpc('app_latest', params: {'p_platform': Platform.isIOS ? 'ios' : 'android'});
      if (answer is! Map || mine == 0) return;
      final build = (answer['build'] as num?)?.toInt() ?? 0;
      final link = '${answer['url'] ?? ''}';
      if (build <= mine || link.isEmpty) return;
      final later = DateTime.tryParse((await SharedPreferences.getInstance()).getString(_key(build)) ?? '');
      if (later != null && DateTime.now().difference(later).inDays < 3) return;
      if (mounted) setState(() { newest = build; url = link; });
    } catch (_) {} // No answer: simply no card.
  }

  Future<void> _later() async {
    final build = newest;
    setState(() => newest = null);
    if (build != null) await (await SharedPreferences.getInstance()).setString(_key(build), DateTime.now().toIso8601String());
  }

  @override
  Widget build(BuildContext context) {
    if (newest == null) return const SizedBox.shrink();
    return Padding(padding: const EdgeInsets.only(top: 10), child: Card(child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Row(children: [
          Icon(Icons.system_update_outlined, color: Color(0xFFF59E0B)),
          SizedBox(width: 12),
          Expanded(child: Text('There is a new version of SmileYobu.', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
        ]),
        const SizedBox(height: 4),
        const Text('Update when it suits you. You can go on using the app.'),
        Align(alignment: AlignmentDirectional.centerEnd, child: Wrap(spacing: 8, children: [
          TextButton(onPressed: _later, child: const Text('Later')),
          FilledButton(onPressed: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication), child: const Text('Update')),
        ])),
      ]),
    )));
  }
}
