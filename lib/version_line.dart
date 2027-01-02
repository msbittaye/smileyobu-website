import 'dart:io' show Platform;

import 'package:package_info_plus/package_info_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'i18n/material.dart';
import 'push_service.dart';

/// Small grey line with the version of the app (owner, 30 Dec 2026): bottom of Profile,
/// Help window and first page. The number comes from the app itself.
class VersionLine extends StatefulWidget {
  const VersionLine({super.key, this.check = false});

  /// Profile: also says if this is the newest version.
  final bool check;

  @override
  State<VersionLine> createState() => _VersionLineState();
}

class _VersionLineState extends State<VersionLine> {
  static String _mine = '';
  int newest = 0;
  String url = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      if (_mine.isEmpty) {
        _mine = (await PackageInfo.fromPlatform()).buildNumber;
        if (mounted) setState(() {});
      }
      if (!widget.check) return;
      final answer = await Supabase.instance.client.rpc('app_latest', params: {'p_platform': Platform.isIOS ? 'ios' : 'android'});
      if (answer is Map && mounted) {
        setState(() {
          newest = (answer['build'] as num?)?.toInt() ?? 0;
          url = '${answer['url'] ?? ''}';
        });
      }
    } catch (_) {/* no connection: only the number */}
  }

  @override
  Widget build(BuildContext context) {
    final mine = int.tryParse(_mine) ?? 0;
    if (mine == 0) return const SizedBox(height: 20);
    final style = TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Column(mainAxisSize: MainAxisSize.min, children: [
      Text('Version $mine · ${Platform.isIOS ? 'iPhone' : 'Android'}', textAlign: TextAlign.center, style: style),
      // Notifications do not work: a short code for SmileYobu; a tap shows the technical words.
      if (widget.check && PushService.code != null) TextButton(
        onPressed: () => showDialog<void>(context: context, builder: (d) => AlertDialog(
          title: Text('Code ${PushService.code}'),
          content: SelectableText(PushService.problem.value ?? ''),
          actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Close'))])),
        child: Text('Code ${PushService.code}', style: style)),
      if (newest > 0 && newest <= mine) Text('You have the newest version.', textAlign: TextAlign.center, style: style),
      if (newest > mine && url.isNotEmpty) TextButton.icon(icon: const Icon(Icons.system_update_outlined),
        onPressed: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication), label: const Text('Update')),
    ]));
  }
}
