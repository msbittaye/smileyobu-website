import 'package:url_launcher/url_launcher.dart';

import 'i18n/material.dart';
import 'service_hours.dart';
import 'version_line.dart';

/// SmileYobu on WhatsApp, for people who prefer to write or to speak a message.
String get smileYobuWhatsApp => ServiceHours.now.value.phone.substring(1);

Future<void> openSmileYobuWhatsApp(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  await ServiceHours.load(); // the newest number
  var opened = false;
  try {
    opened = await launchUrl(Uri.parse('https://wa.me/$smileYobuWhatsApp'), mode: LaunchMode.externalApplication);
  } catch (_) {/* explained below */}
  if (!opened) messenger.showSnackBar(SnackBar(content: Text('WhatsApp could not be opened. Our number is ${ServiceHours.now.value.phoneShown}.')));
}

/// The help button (Ida, 29 Dec 2026): write or call. 'write' = the person wants to write in the app.
/// WhatsApp is only on the first page (owner, 30 Dec 2026): messages in the app reach the whole team.
Future<String?> askHowToContact(BuildContext context) {
  ServiceHours.load();
  return showModalBottomSheet<String>(
    context: context, showDragHandle: true, builder: (sheet) => SafeArea(child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12), child: ValueListenableBuilder<ServiceHours>(
        valueListenable: ServiceHours.now, builder: (_, hours, __) {
          // Closed: only people with a parcel on the way can call.
          final call = hours.isOpen() || hours.canCall;
          return Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('How can we help?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            ListTile(minVerticalPadding: 16,
              leading: const Icon(Icons.chat_bubble_outline, size: 32, color: Color(0xFF1656A0)),
              title: const Text('Write to us', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              subtitle: hours.isOpen() ? null : const Text('You can write at any time.'),
              onTap: () => Navigator.pop(sheet, 'write')),
            ListTile(minVerticalPadding: 16, enabled: call,
              leading: Icon(Icons.call, size: 32, color: call ? const Color(0xFFB45309) : Theme.of(sheet).disabledColor),
              title: const Text('Call us', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              subtitle: Text(call ? hours.text : 'Closed now. We open at ${hours.whenOpen()}.'),
              onTap: () => Navigator.pop(sheet, 'call')),
            const VersionLine(),
          ]);
        }))));
}

/// Opens an empty WhatsApp chat (owner and Ida, 29 Dec 2026): a ready sentence confuses people who do not read.
class WhatsAppButton extends StatelessWidget {
  const WhatsAppButton({super.key, this.label = 'Book or ask by WhatsApp'});
  final String label;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    OutlinedButton.icon(onPressed: () => openSmileYobuWhatsApp(context), icon: const Icon(Icons.chat, color: Color(0xFF1FA855)), label: Text(label)),
    const Padding(padding: EdgeInsets.only(top: 4), child: Text('You can also send a voice message.',
      textAlign: TextAlign.center, style: TextStyle(fontSize: 13))),
  ]);
}
