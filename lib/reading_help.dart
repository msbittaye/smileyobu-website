import 'package:url_launcher/url_launcher.dart';

import 'english_letters.dart';
import 'i18n/material.dart';
import 'top_notice.dart';

/// A name for the person who reads it. Names are saved in English letters; who uses the app in Arabic
/// also sees them in Arabic letters: Fatou Ceesay (فاتو سيسي).
String nameFor(Object? name) {
  final text = '${name ?? ''}'.trim();
  if (AppLanguage.instance.code != 'ar' || hasArabic(text) || !RegExp(r'[A-Za-z]').hasMatch(text)) return text;
  final arabic = inArabicLetters(text);
  return arabic.isEmpty ? text : '$text ($arabic)';
}

/// "Translate" under a chat message or note that somebody else typed: opens Google Translate with the
/// text, in the language of the app of the person who taps. Nothing is sent to Google without a tap.
class TranslateLink extends StatelessWidget {
  const TranslateLink(this.text, {super.key, this.color});
  final String text;
  final Color? color;

  /// Only useful for words, and not for Arabic text when the app is in Arabic.
  static bool useful(String text) {
    final t = text.trim();
    if (t.isEmpty || t == 'null' || chatText(t) != t) return false; // ready-made messages are translated already
    final latin = RegExp(r'[A-Za-zÀ-ÿ]{2}').hasMatch(t);
    return latin || (hasArabic(t) && AppLanguage.instance.code != 'ar');
  }

  Future<void> _open(BuildContext context) async {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final link = Uri.https('translate.google.com', '/', {
      'sl': 'auto', 'tl': AppLanguage.instance.code, 'op': 'translate', 'text': text.trim()});
    var opened = false;
    try {
      opened = await launchUrl(link, mode: LaunchMode.externalApplication);
    } catch (_) {/* explained below */}
    if (!opened) TopNotice.show(overlay, message: 'Google Translate could not be opened. Please try again.');
  }

  @override
  Widget build(BuildContext context) {
    Localizations.maybeLocaleOf(context); // shown again when the language changes
    if (!useful(text)) return const SizedBox.shrink();
    final c = color ?? Theme.of(context).colorScheme.primary;
    return InkWell(
      onTap: () => _open(context),
      borderRadius: BorderRadius.circular(8),
      child: Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.translate, size: 17, color: c),
        const SizedBox(width: 6),
        Text('Translate', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c)),
      ])),
    );
  }
}
