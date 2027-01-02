import 'package:flutter/material.dart' as m show InputDecoration;
import 'package:flutter/services.dart';

import 'country_codes.dart';
import 'english_letters.dart';
import 'english_name.dart' show WesternDigits;
import 'i18n/material.dart';
import 'info_button.dart';

/// A country with its phone code, e.g. 220 · GM · Gambia.
class Country {
  const Country(this.code, this.letters, this.english, this.french, this.arabic);
  final String code, letters, english, french, arabic;

  String get flag => String.fromCharCodes([for (final c in letters.codeUnits) 0x1F1E6 + c - 65]);
  String get name => switch (AppLanguage.instance.code) { 'fr' => french, 'ar' => arabic, _ => english };
}

/// One rule for every phone number in the app. Gambian numbers are kept without +220 (872874494),
/// all others with their code (+12025550143). No spaces, no dashes.
class PhoneRule {
  static final List<Country> countries = [
    for (final r in countryRows.map((x) => x.split('|'))) Country(r[0], r[1], r[2], r[3], r[4]),
  ];
  static final Country gambia = countries.firstWhere((c) => c.letters == 'GM');

  /// Countries where the 0 at the start is only for calls inside the country (07… in the UK is +44 7…).
  static const _dropZero = {
    '20', '27', '31', '32', '33', '40', '41', '43', '44', '46', '49', '60', '61', '62', '63', '64', '66', '81', '82', '84',
    '90', '91', '92', '94', '98', '212', '213', '233', '234', '249', '254', '255', '256', '260', '263', '353', '355', '358',
    '359', '380', '381', '385', '386', '387', '389', '421', '880', '961', '962', '963', '964', '966', '967', '970', '971', '972',
  };

  /// The country and the number after the code. [known] is false for a "+" with a code that does not exist (yet).
  static ({Country country, String local, bool known}) parse(String input, {Country? prefer}) {
    var v = westernDigits(input).replaceAll(RegExp(r'[^0-9+]'), '');
    if (v.startsWith('00')) v = '+${v.substring(2)}';
    final digits = v.replaceAll('+', '');
    if (v.startsWith('+')) {
      for (var n = 1; n <= 3 && n <= digits.length; n++) {
        final code = digits.substring(0, n);
        if (prefer?.code == code) return (country: prefer!, local: digits.substring(n), known: true);
        for (final c in countries) {
          if (c.code == code) return (country: c, local: digits.substring(n), known: true);
        }
      }
      return (country: prefer ?? gambia, local: digits, known: false);
    }
    final withCode = digits.startsWith('220') && (digits.length == 10 || digits.length == 12);
    return (country: gambia, local: withCode ? digits.substring(3) : digits, known: true);
  }

  // The Gambian numbering plan since 4 September 2026 (PURA): Africell 87, QCell 83 and Comium 86 stand
  // before the old 7 digits. Gamcel (9…) and Gamtel (42–49, 56) keep 7 digits until PURA's second step,
  // which has 89 for Gamcel and 44 for Gamtel.
  static final _keepsSeven = RegExp(r'^(9|4[2-9]|56)\d*$');

  /// The operator of an old 7-digit number that now has 9 digits, with its new first two digits.
  static ({String name, String prefix})? _movedTo(String local) {
    if (local.length != 7 || _keepsSeven.hasMatch(local)) return null;
    if (RegExp(r'^(2|7|4[01])').hasMatch(local)) return (name: 'Africell', prefix: '87');
    if (RegExp(r'^[35]').hasMatch(local)) return (name: 'QCell', prefix: '83');
    if (RegExp(r'^(6|8[4-7])').hasMatch(local)) return (name: 'Comium', prefix: '86');
    return null;
  }

  /// A Gambian number as it is dialled now: 7677033 becomes 877677033, also with a 0 in front.
  static String modern(String local) {
    final v = local.startsWith('0') && (local.length == 8 || local.length == 10) ? local.substring(1) : local;
    final moved = _movedTo(v);
    return moved == null ? v : '${moved.prefix}$v';
  }

  /// "Africell", when this is an old 7-digit number that needs 9 digits now.
  static String? oldOperator(String local) => _movedTo(local)?.name;

  static bool _gambian(String local) => local.length == 9
      ? RegExp(r'^(83|86|87|89|44)').hasMatch(local) : local.length == 7 && _keepsSeven.hasMatch(local);

  static String compose(Country country, String local) {
    if (local.isEmpty) return '';
    if (country.code == gambia.code) return local;
    final number = _dropZero.contains(country.code) && local.startsWith('0') ? local.substring(1) : local;
    return number.isEmpty ? '' : '+${country.code}$number';
  }

  /// The number as it is saved. Old Gambian numbers (from contacts, for example) get their new 9 digits.
  static String tidy(String input) {
    if (input.trim().isEmpty) return '';
    final p = parse(input);
    if (p.known && p.country.code == gambia.code) return modern(p.local);
    return p.known ? compose(p.country, p.local) : '+${p.local}';
  }

  /// Gambia: 9 digits, only Gamcel and Gamtel 7. Other countries: no fixed length.
  static bool valid(String input) {
    final p = parse(input);
    if (!p.known) return false;
    if (p.country.code == gambia.code) return _gambian(p.local);
    return p.local.length >= 4 && p.country.code.length + p.local.length <= 15;
  }

  /// For a call or an SMS: always with the country code, so that it also works from abroad.
  /// Short numbers (116, 117) stay as they are.
  static String dial(String input) {
    final p = parse(tidy(input));
    return valid(tidy(input)) ? '+${p.country.code}${p.local}' : input.replaceAll(RegExp(r'[^0-9+]'), '');
  }

  static const gambianHint = 'Africell, QCell and Comium numbers have 9 digits. Gamcel and Gamtel numbers have 7.';
}

/// The box for a phone number: flag and country code on the left (always Gambia first), the number on the right.
/// [controller] holds the number as it is saved (see [PhoneRule]).
class PhoneBox extends StatefulWidget {
  const PhoneBox({super.key, required this.controller, required this.label, this.onChanged, this.enabled = true, this.hint});
  final TextEditingController controller;
  final String label;
  final ValueChanged<String>? onChanged;
  final bool enabled;
  /// Another text under the box, shown together with the rule.
  final String? hint;
  @override
  State<PhoneBox> createState() => _PhoneBoxState();
}

class _PhoneBoxState extends State<PhoneBox> {
  final number = TextEditingController();
  final focus = FocusNode();
  Country country = PhoneRule.gambia;
  String? saved;

  @override
  void initState() {
    super.initState();
    _read();
    widget.controller.addListener(_outside);
    focus.addListener(_redraw);
  }

  @override
  void didUpdateWidget(covariant PhoneBox old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_outside);
      widget.controller.addListener(_outside);
      _read();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_outside);
    focus.dispose();
    number.dispose();
    super.dispose();
  }

  void _redraw() {
    if (!mounted) return;
    // 0877677033 is the same number with the 0 for calls inside the country.
    if (!focus.hasFocus && country.code == PhoneRule.gambia.code && number.text.startsWith('0')) {
      final v = number.text.substring(1);
      if (v.length == 7 || v.length == 9) { _show(v); _save(); }
    }
    setState(() {});
  }

  void _read() {
    saved = widget.controller.text;
    final p = PhoneRule.parse(widget.controller.text, prefer: country);
    country = p.country;
    number.text = p.local;
  }

  /// The number was filled in from somewhere else: contacts, "Myself", the profile.
  void _outside() {
    if (widget.controller.text != saved && mounted) setState(_read);
  }

  void _save() {
    final text = PhoneRule.compose(country, number.text);
    saved = text;
    widget.controller.text = text;
    widget.onChanged?.call(text);
  }

  void _typed(String v) {
    final gambian = country.code == PhoneRule.gambia.code;
    // Pasted or typed with a code: the flag changes by itself.
    if (v.startsWith('+') || v.startsWith('00') || (gambian && v.startsWith('220') && (v.length == 10 || v.length == 12))) {
      final p = PhoneRule.parse(v, prefer: country);
      if (!p.known) { // the code is not complete yet, or does not exist
        saved = v;
        widget.controller.text = v;
        widget.onChanged?.call(v);
        return setState(() {});
      }
      country = p.country;
      _show(p.local);
    } else if (v.contains('+')) {
      _show(v.replaceAll('+', ''));
    }
    setState(_save);
  }

  void _show(String text) => number.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));

  Future<void> _choose() async {
    final chosen = await showModalBottomSheet<Country>(context: context, isScrollControlled: true, showDragHandle: true,
      builder: (_) => _CountryList(chosen: country));
    if (chosen == null || !mounted) return;
    setState(() { country = chosen; _save(); });
    focus.requestFocus();
  }

  /// 877 677 033, kept from left to right also in an Arabic sentence.
  static String _spaced(String v) => '\u2066${v.replaceAllMapped(RegExp(r'(\d{3})(?=\d)'), (m) => '${m[1]} ')}\u2069';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final gambian = country.code == PhoneRule.gambia.code;
    // Red only after typing is finished, not at the first digit.
    final wrong = number.text.isNotEmpty && !focus.hasFocus && !PhoneRule.valid(PhoneRule.compose(country, number.text));
    final line = wrong ? scheme.error : scheme.outline;
    // An old number of 7 digits: say so, and offer the right one with one tap.
    final old = gambian ? PhoneRule.oldOperator(number.text) : null;
    final hint = gambian ? PhoneRule.gambianHint : 'Please check this number.';
    // The rule stands behind the information sign; it shows by itself only when the number is wrong.
    final info = [if (gambian) PhoneRule.gambianHint else 'Type the number without the country code.', if (widget.hint != null) widget.hint!].join(' ');
    OutlineInputBorder border(Color c, double w) =>
        OutlineInputBorder(borderRadius: BorderRadius.circular(5), borderSide: BorderSide(color: c, width: w));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(padding: const EdgeInsets.only(left: 2, right: 2, bottom: 4),
        child: Text(widget.label, style: TextStyle(fontSize: 13, color: wrong ? scheme.error : scheme.onSurfaceVariant))),
      // Phone numbers run from left to right in every language.
      Directionality(textDirection: TextDirection.ltr, child: TextField(
        controller: number, focusNode: focus, enabled: widget.enabled,
        keyboardType: TextInputType.phone,
        inputFormatters: [const WesternDigits(), FilteringTextInputFormatter.allow(RegExp(r'[0-9+]')), LengthLimitingTextInputFormatter(18)],
        style: const TextStyle(fontSize: 17, letterSpacing: 0.5),
        onChanged: _typed,
        decoration: m.InputDecoration(
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          enabledBorder: border(line, wrong ? 2 : 1), disabledBorder: border(scheme.outlineVariant, 1),
          focusedBorder: border(const Color(0xFFF59E0B), 2), border: border(line, 1),
          prefixIconConstraints: const BoxConstraints(minHeight: 48),
          suffixIcon: InfoButton(info, title: 'Telephone number'),
          prefixIcon: Padding(padding: const EdgeInsets.only(right: 12), child: Semantics(
            button: true, label: '${tr('Country code')}: ${country.name} +${country.code}', excludeSemantics: true,
            onTap: widget.enabled ? _choose : null,
            child: InkWell(
              onTap: widget.enabled ? _choose : null,
              child: Container(
                height: 48, margin: const EdgeInsets.all(1), padding: const EdgeInsets.only(left: 10, right: 4),
                decoration: BoxDecoration(
                  color: dark ? const Color(0xFF2A3442) : const Color(0xFFFFF1DC),
                  borderRadius: const BorderRadius.horizontal(left: Radius.circular(4)),
                  border: Border(right: BorderSide(color: scheme.outlineVariant))),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  PlainText(country.flag, style: const TextStyle(fontSize: 20)),
                  const SizedBox(width: 6),
                  PlainText('+${country.code}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  const Icon(Icons.arrow_drop_down, size: 22),
                ]),
              ),
            ),
          )),
        ),
      )),
      if (wrong && old == null) Padding(padding: const EdgeInsets.fromLTRB(2, 4, 2, 0),
        child: Text(hint, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: scheme.error))),
      // Says what is wrong and puts it right with one tap.
      if (old != null && widget.enabled) Container(
        margin: const EdgeInsets.only(top: 8), padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(10)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('$old numbers have 9 digits now.', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Color(0xFF3D2E00))),
          const SizedBox(height: 8),
          FilledButton.icon(
            icon: const Icon(Icons.touch_app_outlined, size: 20),
            label: Text('Tap to change it to ${_spaced(PhoneRule.modern(number.text))}', textAlign: TextAlign.center),
            onPressed: () => setState(() { _show(PhoneRule.modern(number.text)); _save(); }),
          ),
        ])),
    ]);
  }
}

/// All countries by code, Gambia on top, with a search box.
class _CountryList extends StatefulWidget {
  const _CountryList({required this.chosen});
  final Country chosen;
  @override
  State<_CountryList> createState() => _CountryListState();
}

class _CountryListState extends State<_CountryList> {
  String search = '';

  @override
  Widget build(BuildContext context) {
    final q = westernDigits(search).trim().toLowerCase().replaceFirst('+', '');
    final all = [PhoneRule.gambia, ...PhoneRule.countries.where((c) => c != PhoneRule.gambia)];
    final list = q.isEmpty ? all : [
      for (final c in all)
        if (c.code.startsWith(q) || c.name.toLowerCase().contains(q) || c.english.toLowerCase().contains(q)) c,
    ];
    return SafeArea(child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(height: MediaQuery.sizeOf(context).height * 0.7, child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: Text('Country code', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
          Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: TextField(
            onChanged: (v) => setState(() => search = v),
            decoration: const InputDecoration(hintText: 'Search a country or a code', prefixIcon: Icon(Icons.search),
              border: OutlineInputBorder()))),
          Expanded(child: list.isEmpty
              ? const Center(child: Text('No country found.'))
              : ListView.builder(itemCount: list.length, itemBuilder: (context, i) {
                  final c = list[i];
                  final on = c == widget.chosen;
                  return ListTile(
                    dense: true, selected: on,
                    leading: PlainText(c.flag, style: const TextStyle(fontSize: 24)),
                    title: Row(children: [
                      SizedBox(width: 62, child: PlainText('\u2066+${c.code}\u2069', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
                      Expanded(child: PlainText(c.name, style: const TextStyle(fontSize: 16))),
                    ]),
                    trailing: on ? const Icon(Icons.check, color: Color(0xFFB45309)) : null,
                    onTap: () => Navigator.pop(context, c),
                  );
                })),
        ])),
    ));
  }
}
