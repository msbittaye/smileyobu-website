import 'package:flutter/services.dart';

import 'english_letters.dart';
import 'i18n/material.dart';

/// Phone and number fields: numerals typed as ٣٢١ become 321.
class WesternDigits extends TextInputFormatter {
  const WesternDigits();
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) =>
      newValue.copyWith(text: westernDigits(newValue.text)); // the length stays the same
}

class _Correction {
  const _Correction(this.arabic, this.english);
  final String arabic, english;
}

/// Under every field for a name: when the name is typed in Arabic letters, this shows it in English
/// letters, to check and correct. Everybody (riders, Dispatch, recipients) sees the name in English letters.
///
/// Read the name with [EnglishName.of] instead of controller.text.
class EnglishName extends StatefulWidget {
  const EnglishName(this.typed, {super.key, this.enabled = true, this.onChanged});
  final TextEditingController typed;
  final bool enabled;
  final VoidCallback? onChanged;

  static final _corrections = Expando<_Correction>();

  /// The name to save: in English letters, with the correction of the person if there is one.
  static String of(TextEditingController typed) {
    final c = _corrections[typed];
    final name = c != null && c.arabic == typed.text ? c.english : typed.text;
    return inEnglishLetters(name).trim();
  }

  @override
  State<EnglishName> createState() => _EnglishNameState();
}

class _EnglishNameState extends State<EnglishName> {
  final english = TextEditingController();
  String shownFor = '';

  @override
  void initState() {
    super.initState();
    shownFor = widget.typed.text;
    english.text = EnglishName.of(widget.typed);
    widget.typed.addListener(_typed);
  }

  @override
  void didUpdateWidget(EnglishName old) {
    super.didUpdateWidget(old);
    if (old.typed == widget.typed) return;
    old.typed.removeListener(_typed);
    widget.typed.addListener(_typed);
    shownFor = widget.typed.text;
    english.text = EnglishName.of(widget.typed);
  }

  @override
  void dispose() {
    widget.typed.removeListener(_typed);
    english.dispose();
    super.dispose();
  }

  void _typed() {
    if (!mounted || widget.typed.text == shownFor) return; // only the cursor moved
    setState(() {
      shownFor = widget.typed.text;
      english.text = EnglishName.of(widget.typed);
    });
  }

  @override
  Widget build(BuildContext context) => !hasArabic(widget.typed.text)
      ? const SizedBox.shrink()
      : Padding(padding: const EdgeInsets.only(top: 10), child: TextField(
          controller: english,
          enabled: widget.enabled,
          textDirection: TextDirection.ltr,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'The name in English letters *',
            helperText: 'This name is shown to the others. Please check the spelling.', helperMaxLines: 2,
            border: OutlineInputBorder()),
          onChanged: (v) {
            EnglishName._corrections[widget.typed] = _Correction(widget.typed.text, v);
            widget.onChanged?.call();
          },
        ));
}
