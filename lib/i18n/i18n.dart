import 'package:flutter/material.dart' hide Text, InputDecoration, Tab, NavigationDestination;
import 'package:flutter/material.dart' as m;
import 'package:shared_preferences/shared_preferences.dart';

import 'texts_ar.dart';
import 'texts_fr.dart';

/// The language of the app: English, French or Arabic. The screens are written in English; every
/// text is translated at the moment it is shown (see [tr]). Dispatch screens stay in English.
///
/// To change a translation: edit texts_fr.dart or texts_ar.dart (right side only; keep every {}).
class AppLanguage extends ChangeNotifier {
  AppLanguage._();
  static final instance = AppLanguage._();
  static const _key = 'spectrum_language';
  static const names = {'en': 'English', 'fr': 'Français', 'ar': 'العربية'};

  String _code = 'en';
  String get code => _code;
  Locale get locale => _code == 'en' ? const Locale('en', 'GB') : Locale(_code);
  static const supported = [Locale('en', 'GB'), Locale('fr'), Locale('ar')];

  /// The saved choice; the first time the language of the phone, when we have it.
  Future<void> load() async {
    final phone = WidgetsBinding.instance.platformDispatcher.locale.languageCode;
    if (names.containsKey(phone)) _code = phone;
    try {
      final saved = (await SharedPreferences.getInstance()).getString(_key);
      if (saved != null && names.containsKey(saved)) _code = saved;
    } catch (_) {/* the language of the phone is used */}
    notifyListeners();
  }

  Future<void> choose(String code) async {
    if (!names.containsKey(code)) return;
    _code = code;
    notifyListeners();
    try {
      await (await SharedPreferences.getInstance()).setString(_key, code);
    } catch (_) {/* the choice still applies until the app is closed */}
  }
}

class _Dictionary {
  _Dictionary(this.texts) {
    final keys = texts.keys.where((k) => k.contains('{}')).toList()
      ..sort((a, b) => b.length.compareTo(a.length)); // the most exact sentence first
    patterns = [
      for (final k in keys) (RegExp('^${k.split('{}').map(RegExp.escape).join('(.+?)')}\$', dotAll: true), texts[k]!),
    ];
  }
  final Map<String, String> texts;
  late final List<(RegExp, String)> patterns;
  final cache = <String, String>{};
}

final _dictionaries = <String, _Dictionary>{};
final _sentenceEnd = RegExp(r'(?<=[.!?…])\s+(?=[^a-z\s])');
final _phoneNumber = RegExp(r'^\+?[\d\s-]{5,}$');

/// [text] in the chosen language. What is not in the list (names, addresses, amounts) stays as it is.
String tr(String text) {
  final code = AppLanguage.instance.code;
  if (code == 'en' || text.trim().isEmpty) return text;
  final d = _dictionaries.putIfAbsent(code, () => _Dictionary(code == 'fr' ? frTexts : arTexts));
  final known = d.cache[text];
  if (known != null) return known;
  final result = _whole(d, text, code == 'ar');
  if (d.cache.length > 3000) d.cache.clear();
  return d.cache[text] = result;
}

String _whole(_Dictionary d, String text, bool rtl) {
  final exact = d.texts[text.trim()];
  if (exact != null) return exact;
  if (rtl && _phoneNumber.hasMatch(text)) return '\u2066$text\u2069';
  return text.split('\n').map((line) => line.split(' · ').map((part) {
    final out = StringBuffer();
    var from = 0;
    for (final gap in _sentenceEnd.allMatches(part)) {
      out..write(_sentence(d, part.substring(from, gap.start), rtl))..write(gap[0]);
      from = gap.end;
    }
    out.write(_sentence(d, part.substring(from), rtl));
    return out.toString();
  }).join(' · ')).join('\n');
}

String _sentence(_Dictionary d, String raw, bool rtl) {
  final s = raw.trim();
  if (s.isEmpty) return raw;
  final exact = d.texts[s];
  if (exact != null) return raw.replaceFirst(s, exact);
  // The name of a box that must be filled in: "First name(s) *".
  if (s.endsWith(' *')) {
    final t = d.texts[s.substring(0, s.length - 2)];
    if (t != null) return raw.replaceFirst(s, '$t *');
  }
  // The same sentence with or without a full stop.
  if (s.endsWith('.')) {
    final t = d.texts[s.substring(0, s.length - 1)];
    if (t != null) return raw.replaceFirst(s, '$t.');
  } else {
    final t = d.texts['$s.'];
    if (t != null) return raw.replaceFirst(s, t.endsWith('.') ? t.substring(0, t.length - 1) : t);
  }
  for (final (pattern, to) in d.patterns) {
    final match = pattern.firstMatch(s);
    if (match == null) continue;
    final parts = to.split('{}');
    final out = StringBuffer(parts.first);
    for (var i = 1; i < parts.length; i++) {
      final value = i <= match.groupCount ? match[i] ?? '' : '';
      final own = d.texts[value.trim()];
      // Names and numbers keep their own direction inside an Arabic sentence.
      out..write(own ?? (rtl ? '\u2068$value\u2069' : value))..write(parts[i]);
    }
    return raw.replaceFirst(s, out.toString());
  }
  return raw;
}

/// Ready-made chat messages are shown in the reader's language; everything people type stays as typed.
const _readyMessages = {
  'On my way', 'Coming in 5 minutes', 'Please call me',
  'I need help with my account', 'Question about my delivery', 'Payment question', 'I want to report a problem',
  'My package is late', 'My package is lost or damaged',
  'My parcel is late', 'My parcel is lost or damaged', // messages from before version 21
  'I want to change or cancel my booking', 'Question about riding',
  // The instant answer of the server (SQL 067).
  'Thank you for your message! We have received it. A person from SmileYobu will answer you here as soon as possible. '
      'Is it urgent? Call +220 866 536 508.',
};
String chatText(String body) => _readyMessages.contains(body.trim())
    || body.startsWith('Thank you for your message! We have received it. ') ? tr(body) : body;

// ---------------------------------------------------------------------------
// The usual Flutter elements, showing their texts in the chosen language.

class Text extends StatelessWidget {
  const Text(String this.data, {super.key, this.style, this.textAlign, this.maxLines, this.overflow, this.softWrap, this.semanticsLabel}) : span = null;
  const Text.rich(InlineSpan this.span, {super.key, this.style, this.textAlign, this.maxLines, this.overflow, this.softWrap, this.semanticsLabel}) : data = null;
  final String? data;
  final InlineSpan? span;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;
  final bool? softWrap;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    Localizations.maybeLocaleOf(context); // shown again when the language changes
    final s = span;
    if (s != null) {
      return m.Text.rich(s, style: style, textAlign: textAlign, maxLines: maxLines, overflow: overflow, softWrap: softWrap,
        semanticsLabel: semanticsLabel);
    }
    return m.Text(tr(data ?? ''), style: style, textAlign: textAlign, maxLines: maxLines, overflow: overflow, softWrap: softWrap,
      semanticsLabel: semanticsLabel);
  }
}

/// A text exactly as it is (names of languages, what people typed).
class PlainText extends StatelessWidget {
  const PlainText(this.data, {super.key, this.style});
  final String data;
  final TextStyle? style;
  @override
  Widget build(BuildContext context) => m.Text(data, style: style);
}

String? _orNull(String? s) => s == null ? null : tr(s);

class InputDecoration extends m.InputDecoration {
  const InputDecoration({super.labelText, super.hintText, super.helperText, super.helperMaxLines, super.errorText,
      super.counterText, super.prefixText, super.prefixIcon, super.suffixIcon, super.border, super.isDense});
  @override
  String? get labelText => _orNull(super.labelText);
  @override
  String? get hintText => _orNull(super.hintText);
  @override
  String? get helperText => _orNull(super.helperText);
  @override
  String? get errorText => _orNull(super.errorText);
}

class Tab extends m.Tab {
  const Tab({super.key, super.text, super.icon, super.child});
  @override
  String? get text => _orNull(super.text);
  @override
  Widget build(BuildContext context) {
    Localizations.maybeLocaleOf(context); // shown again when the language changes
    return super.build(context);
  }
}

class NavigationDestination extends m.NavigationDestination {
  const NavigationDestination({super.key, required super.icon, super.selectedIcon, required super.label});
  @override
  String get label => tr(super.label);
  @override
  Widget build(BuildContext context) {
    Localizations.maybeLocaleOf(context);
    return super.build(context);
  }
}

// ---------------------------------------------------------------------------
// Choosing the language

/// 🌐 on the first screen: English · Français · العربية.
class LanguageButton extends StatelessWidget {
  const LanguageButton({super.key, this.small = false});
  /// Only the globe and two letters, for the bar at the top of Home.
  final bool small;
  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: 'English · Français · العربية',
    onSelected: AppLanguage.instance.choose,
    itemBuilder: (_) => [
      for (final l in AppLanguage.names.entries)
        CheckedPopupMenuItem(value: l.key, checked: l.key == AppLanguage.instance.code, child: PlainText(l.value)),
    ],
    child: Padding(padding: EdgeInsets.symmetric(horizontal: small ? 6 : 12, vertical: 8), child: Row(mainAxisSize: MainAxisSize.min, children: [
      const Icon(Icons.language),
      SizedBox(width: small ? 3 : 6),
      PlainText(small ? AppLanguage.instance.code.toUpperCase() : AppLanguage.names[AppLanguage.instance.code]!, style: const TextStyle(fontWeight: FontWeight.w600)),
    ])),
  );
}

/// Profile: the three languages next to each other.
class LanguageChoice extends StatelessWidget {
  const LanguageChoice({super.key});
  @override
  Widget build(BuildContext context) {
    Localizations.maybeLocaleOf(context);
    return Wrap(spacing: 8, children: [
      for (final l in AppLanguage.names.entries) ChoiceChip(
        // The Arabic letters are small and thin in the phone's font, so they looked switched off.
        label: PlainText(l.value, style: l.key == 'ar' ? const TextStyle(fontSize: 18, fontWeight: FontWeight.w800) : null),
        selected: l.key == AppLanguage.instance.code,
        onSelected: (_) => AppLanguage.instance.choose(l.key),
      ),
    ]);
  }
}
