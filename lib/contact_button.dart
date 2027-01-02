import 'package:flutter_native_contact_picker/flutter_native_contact_picker.dart';

import 'english_letters.dart';
import 'info_button.dart';
import 'phone_box.dart';
import 'i18n/material.dart';
import 'main.dart' show Place, SpectrumNameGuide, SpectrumPhoneGuide;

/// "Fill in name and number from contacts": opens the phone's own contact list and fills in the name and the number of the
/// one person who is chosen. The app needs no permission and never sees the other contacts.
class ContactButton extends StatelessWidget {
  const ContactButton({super.key, required this.name, required this.place, required this.onChanged});
  final TextEditingController name;
  final Place place;
  final VoidCallback onChanged;

  /// The number without spaces and brackets; Gambian numbers without +220.
  static String cleanPhone(String input) {
    return PhoneRule.tidy(input);
  }

  /// The name without emojis and signs; empty when the contact has only a number.
  static String cleanName(String input) {
    final v = input.replaceAll(RegExp(r"[^\p{L}\p{M}\p{N}\s.'’-]", unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ').trim();
    return SpectrumNameGuide.valid(v) || hasArabic(v) ? v : '';
  }

  Future<void> _choose(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final contact = await FlutterNativeContactPicker().selectPhoneNumber();
      if (contact == null || !context.mounted) return; // closed without choosing
      final number = cleanPhone(contact.selectedPhoneNumber ?? '');
      final person = cleanName(contact.fullName ?? '');
      if (person.isNotEmpty) name.text = person;
      // Another person: the numbers of the person before are no longer right.
      if (number.isNotEmpty) {
        place.phones
          ..clear()
          ..add(number);
      }
      onChanged();
    } catch (_) {
      messenger.showSnackBar(const SnackBar(
        content: Text('Your contacts could not be opened. Please type the name and the number.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final number = place.phones.isEmpty ? '' : place.phones.first.trim();
    return Padding(padding: const EdgeInsets.only(top: 2), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Small, because typing the name works too.
        Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(child: TextButton.icon(
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
            onPressed: () => _choose(context),
            icon: const Icon(Icons.contacts_outlined, size: 20),
            label: const Text('Fill in name and number from contacts'))),
          const InfoButton('Choose a person from the contact list of your phone. The name and the number are filled in for you. '
              'SmileYobu does not see your other contacts.', title: 'From your contacts'),
        ]),
        // The number box appears only after a place is chosen, so the number is shown here until then.
        if (place.method == null && number.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6),
          child: Text('Telephone number: $number',
            style: TextStyle(color: SpectrumPhoneGuide.unusual(number) ? Colors.red : null))),
      ]));
  }
}
