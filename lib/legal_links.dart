import 'package:url_launcher/url_launcher.dart';

import 'i18n/material.dart';
import 'top_notice.dart';

/// Links to the privacy policy and the terms on the website, in the language of the app.
class LegalLinks extends StatelessWidget {
  const LegalLinks({super.key, this.footer = false});
  /// Small and centred, as the last line of the page.
  final bool footer;

  static Future<void> open(BuildContext context, String page) async {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    var opened = false;
    try {
      opened = await launchUrl(Uri.https('smileyobu.com', '/$page', {'lang': AppLanguage.instance.code}),
          mode: LaunchMode.externalApplication);
    } catch (_) {/* explained below */}
    if (!opened) TopNotice.show(overlay, message: 'The page could not be opened. You can read it on smileyobu.com.');
  }

  @override
  Widget build(BuildContext context) => footer ? Padding(padding: const EdgeInsets.only(top: 28), child: Wrap(
      alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, children: [
    TextButton(onPressed: () => open(context, 'privacy.html'), child: const Text('Privacy policy', style: TextStyle(fontSize: 13))),
    TextButton(onPressed: () => open(context, 'terms.html'), child: const Text('Terms of service', style: TextStyle(fontSize: 13))),
  ])) : Wrap(spacing: 4, children: [
    TextButton.icon(onPressed: () => open(context, 'privacy.html'),
      icon: const Icon(Icons.privacy_tip_outlined, size: 18), label: const Text('Privacy policy')),
    TextButton.icon(onPressed: () => open(context, 'terms.html'),
      icon: const Icon(Icons.description_outlined, size: 18), label: const Text('Terms of service')),
  ]);
}
