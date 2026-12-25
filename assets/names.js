// Made from lib/english_letters.dart of the app: names in English and in Arabic letters. Do not change here.
(function () {
// Names typed in Arabic letters, written in English letters (not translated): محمد جالو = Muhammed Jallow.
// Arabic usually leaves out the short vowels, so a name that is not in the list is a good guess:
// the person always sees the result and can correct it (english_name.dart).

/// Common names in The Gambia and the region: Arabic letters = the usual spelling in English letters.
/// Left side without vowel signs, أ إ آ written as ا, ى as ي, ة as ه.
const commonNames = {
  // First names, men
  'محمد': 'Muhammed', 'محمدو': 'Muhammadou', 'مامادو': 'Mamadou', 'مامادي': 'Mamadi', 'مودو': 'Modou',
  'احمد': 'Ahmed', 'احمدو': 'Ahmadou', 'امادو': 'Amadou', 'محمود': 'Mahmoud', 'مصطفي': 'Mustapha', 'الامين': 'Lamin', 'لامين': 'Lamin', 'امين': 'Amin',
  'ابراهيم': 'Ebrima', 'ابريما': 'Ebrima', 'ابراهيما': 'Ibrahima', 'عثمان': 'Ousman', 'عثمانو': 'Ousmanou', 'اوسمان': 'Ousman', 'عمر': 'Omar', 'عمرو': 'Amr', 'عمار': 'Ammar',
  'علي': 'Ali', 'عليو': 'Alieu', 'اليو': 'Alieu', 'حسن': 'Hassan', 'الحسن': 'Alhassan', 'حسين': 'Hussein', 'الحسين': 'Alhussein', 'حسينو': 'Ousainou', 'اسانا': 'Assan', 'عبدالله': 'Abdoulie',
  'عبداللاي': 'Abdoulaye', 'عبدولاي': 'Abdoulie', 'عبدو': 'Abdou', 'عبد': 'Abdou', 'عبدالرحمن': 'Abdourahman', 'عبدالرحيم': 'Abdourahim', 'عبدالقادر': 'Abdoulkadir', 'عبدالعزيز': 'Abdoulaziz',
  'ابوبكر': 'Abubacarr', 'بكر': 'Bakr', 'بكاري': 'Bakary', 'باكاري': 'Bakary', 'بوبكر': 'Bubacarr', 'بوبكار': 'Bubacarr', 'اسماعيل': 'Ismaila', 'اسماعيلا': 'Ismaila',
  'يوسف': 'Yusupha', 'يوسفو': 'Yusupha', 'يوسفا': 'Yusupha', 'يحيي': 'Yahya', 'يحي': 'Yahya', 'موسي': 'Musa', 'عيسي': 'Isa', 'سليمان': 'Sulayman', 'سليماني': 'Sulaymane', 'داود': 'Dawda', 'داودا': 'Dawda',
  'ادم': 'Adam', 'اداما': 'Adama', 'ادريس': 'Idrissa', 'ادريسا': 'Idrissa', 'صالح': 'Saleh', 'صالحو': 'Salihu', 'الحاج': 'Alhagie', 'الحاجي': 'Alhagie', 'حاج': 'Haj', 'الشيخ': 'Cheikh', 'شيخ': 'Sheikh', 'شيخو': 'Seikou', 'سيكو': 'Seikou',
  'سعيد': 'Saeed', 'سيدي': 'Sidi', 'سيديا': 'Sidia', 'خالد': 'Khalid', 'خليل': 'Khalil', 'خليفه': 'Khalifa', 'بلال': 'Bilal', 'طارق': 'Tariq', 'جبريل': 'Jibril', 'جبريلا': 'Jibrilla', 'كريم': 'Karim', 'عبدالكريم': 'Abdoulkarim',
  'حمزه': 'Hamza', 'حامد': 'Hamid', 'حامدو': 'Hamadou', 'حميد': 'Hamid', 'انس': 'Anas', 'ياسين': 'Yassin', 'مالك': 'Malick', 'مالكي': 'Maliki', 'مبارك': 'Mubarak', 'منصور': 'Mansour', 'نوح': 'Nuha', 'نوحا': 'Nuha', 'هارون': 'Haruna', 'هارونا': 'Haruna',
  'زكريا': 'Zakaria', 'يعقوب': 'Yankuba', 'يعقوبا': 'Yankuba', 'يانكوبا': 'Yankuba', 'كيبا': 'Kebba', 'كيبه': 'Kebba', 'لانديغ': 'Landing', 'سانا': 'Sanna', 'طاهر': 'Tahir', 'طاهرو': 'Tahirou', 'الطيب': 'Tayib', 'طيب': 'Tayib', 'بابوكار': 'Baboucarr', 'بابكر': 'Baboucarr',
  'بابا': 'Baba', 'باي': 'Baye', 'مام': 'Mam', 'جمال': 'Jamal', 'فيصل': 'Faisal', 'رشيد': 'Rashid', 'نور': 'Nour', 'نورالدين': 'Nourdine', 'صلاح': 'Salah', 'صلاحالدين': 'Salahdine', 'ابو': 'Abu', 'بن': 'Bin', 'ابن': 'Ibn', 'بنت': 'Bint',
  // First names, women
  'فاطمه': 'Fatima', 'فاطماتا': 'Fatoumatta', 'فاتو': 'Fatou', 'فاطو': 'Fatou', 'فاتوماتا': 'Fatoumatta', 'فاطمتا': 'Fatoumatta', 'مريم': 'Mariam', 'مريما': 'Mariama', 'مارياما': 'Mariama', 'عايشه': 'Aisha', 'ايساتو': 'Isatou', 'عيساتو': 'Isatou', 'ايساتا': 'Isata',
  'خديجه': 'Khadija', 'خديجاتو': 'Kaddijatou', 'خديجتو': 'Kaddijatou', 'امينه': 'Amina', 'اميناتا': 'Aminata', 'امنه': 'Amna', 'حواء': 'Awa', 'حوا': 'Awa', 'اوا': 'Awa', 'اوه': 'Awa', 'زينب': 'Zainab', 'زينبو': 'Jainaba', 'جاينابا': 'Jainaba', 'جينابا': 'Jainaba',
  'حليمه': 'Halima', 'حليماتو': 'Halimatou', 'سلمي': 'Salma', 'سارا': 'Sarah', 'ساره': 'Sarah', 'سيره': 'Sira', 'سيرا': 'Sira', 'رقيه': 'Rukia', 'روكي': 'Rohey', 'رحمه': 'Rahma', 'راماتا': 'Ramata', 'راماتولاي': 'Ramatoulie', 'نداي': 'Ndey', 'انداي': 'Ndey', 'ماما': 'Mama', 'بنتا': 'Binta', 'بينتا': 'Binta',
  'بنتو': 'Bintou', 'بينتو': 'Bintou', 'كومبا': 'Kumba', 'هاوا': 'Hawa', 'نافيساتو': 'Nafisatou', 'نفيسه': 'Nafisa', 'اداي': 'Adai', 'ايدا': 'Ida', 'عيده': 'Ida', 'ياما': 'Yama', 'ليلي': 'Layla', 'نوره': 'Noura', 'هند': 'Hind', 'سميه': 'Sumaya', 'صفيه': 'Safiya', 'اسماء': 'Asma', 'هاجر': 'Hajar', 'تيدا': 'Tida', 'مايمونا': 'Maimuna', 'ميمونه': 'Maimuna',
  // More names
  'منير': 'Mounir', 'يونس': 'Yunus', 'اسامه': 'Usama', 'ايوب': 'Ayoub', 'ندي': 'Nada', 'ساميه': 'Samia', 'معاذ': 'Muadh', 'سعاد': 'Souad', 'عماد': 'Imad', 'هشام': 'Hisham',
  'ثريا': 'Thuraya', 'ضياء': 'Diya', 'مومن': 'Mumin', 'هبه': 'Hiba', 'قاسم': 'Qasim', 'غسان': 'Ghassan', 'سفيان': 'Sufyan', 'رضوان': 'Ridwan', 'الله': 'Allah', 'عادل': 'Adil',
  'حبيب': 'Habib', 'جميله': 'Jamila', 'امل': 'Amal', 'وليد': 'Walid', 'سمير': 'Samir', 'بشير': 'Bashir', 'ناصر': 'Nasir', 'سالم': 'Salim', 'سليم': 'Salim', 'عباس': 'Abbas', 'كلثوم': 'Kalthoum', 'هدي': 'Huda', 'مني': 'Mona', 'اسيا': 'Asiya',
  'سعد': 'Saad', 'حسنه': 'Hasna', 'عثمانه': 'Ousmana', 'ادما': 'Adama', 'لطيفه': 'Latifa', 'كوثر': 'Kawthar', 'توفيق': 'Tawfiq',
  // Family names
  'جالو': 'Jallow', 'ديالو': 'Diallo', 'سيسي': 'Ceesay', 'سيساي': 'Ceesay', 'توري': 'Touray', 'توراي': 'Touray', 'جوب': 'Jobe', 'جوبي': 'Jobe', 'ديوب': 'Diop', 'سانيه': 'Sanneh', 'ساني': 'Sanneh', 'سني': 'Sanneh', 'باه': 'Bah', 'با': 'Bah', 'باري': 'Barry', 'كامارا': 'Camara', 'كمارا': 'Camara', 'داربو': 'Darboe',
  'درامي': 'Drammeh', 'دراميه': 'Drammeh', 'انجاي': 'Njie', 'نجاي': 'Njie', 'نجي': 'Njie', 'سار': 'Sarr', 'صار': 'Sarr', 'سو': 'Sowe', 'سوو': 'Sowe', 'فاي': 'Faye', 'كولي': 'Colley', 'بوجانغ': 'Bojang', 'بوجانج': 'Bojang', 'جاتا': 'Jatta', 'جامي': 'Jammeh', 'جامع': 'Jammeh', 'ماني': 'Manneh', 'مانيه': 'Manneh', 'مارونغ': 'Marong', 'مارونج': 'Marong',
  'سيلا': 'Sillah', 'صيلا': 'Sillah', 'سينغاتي': 'Singhateh', 'سينغاتيه': 'Singhateh', 'جاني': 'Janneh', 'جانيه': 'Janneh', 'كينتي': 'Kinteh', 'كنتي': 'Kinteh', 'كيتا': 'Keita', 'كونتي': 'Conteh', 'كونتيه': 'Conteh', 'ديبا': 'Dibba', 'فوفانا': 'Fofana', 'غاي': 'Gaye', 'بالدي': 'Baldeh', 'بالديه': 'Baldeh', 'باجي': 'Badjie', 'بادجي': 'Badjie', 'بيتاي': 'Bittaye', 'بيتايي': 'Bittaye',
  'دانسو': 'Danso', 'تشام': 'Cham', 'خان': 'Khan', 'امباي': 'Mbye', 'مباي': 'Mbye', 'اندو': 'Ndow', 'ندو': 'Ndow', 'سيكا': 'Secka', 'سونكو': 'Sonko', 'سوسو': 'Suso', 'تراولي': 'Trawally', 'تراوري': 'Traore', 'كروبالي': 'Krubally', 'فاتي': 'Fatty', 'غاساما': 'Gassama', 'جاساما': 'Gassama', 'كانتي': 'Kanteh', 'جاوارا': 'Jawara', 'جاو': 'Jawo', 'جاوو': 'Jawo',
  'كوجابي': 'Kujabi', 'نياسي': 'Nyassi', 'سابالي': 'Sabally', 'سامبو': 'Sambou', 'ساماتي': 'Samateh', 'سيما': 'Sima', 'تامبا': 'Tamba', 'تونكارا': 'Tunkara', 'واغي': 'Waggeh', 'كاه': 'Kah', 'كا': 'Kah', 'سال': 'Sall', 'سي': 'Sey', 'تال': 'Tall', 'غي': 'Gueye', 'مانجانغ': 'Manjang', 'كوياتي': 'Kuyateh', 'كوياتيه': 'Kuyateh', 'دامبا': 'Damba', 'دابو': 'Dabo', 'ديابي': 'Diaby', 'سيك': 'Seck',
};

const englishLetters = {
  'ب': 'b', 'ت': 't', 'ث': 'th', 'ج': 'j', 'ح': 'h', 'خ': 'kh', 'د': 'd', 'ذ': 'dh', 'ر': 'r', 'ز': 'z', 'س': 's', 'ش': 'sh', 'ص': 's', 'ض': 'd', 'ط': 't', 'ظ': 'z', 'غ': 'gh',
  'ف': 'f', 'ق': 'q', 'ك': 'k', 'ل': 'l', 'م': 'm', 'ن': 'n', 'ه': 'h', 'پ': 'p', 'چ': 'ch', 'ڤ': 'v', 'گ': 'g', 'ݣ': 'g', 'ڠ': 'g', 'ژ': 'j', 'ڭ': 'g',
};

const hasArabic=(text)=>/[\u0621-\u064A\u066E-\u06D3\u0750-\u077F\uFB50-\uFDFF\uFE70-\uFEFC]/.test(text);

/// Phone numbers typed with Arabic numerals: ٣٢١ = 321.
function westernDigits(text) {
  var out = '';
  for (var i = 0; i < text.length; i++) {
    const a = '٠١٢٣٤٥٦٧٨٩'.indexOf(text[i]);
    const b = '۰۱۲۳۴۵۶۷۸۹'.indexOf(text[i]);
    out += a >= 0 ? `${a}` : b >= 0 ? `${b}` : text[i];
  }
  return out;
}

const _plain = (word) => word
    .replaceAll(/[\u0640\u064B-\u065F\u0670\u200B-\u200F\u202A-\u202E\u2066-\u2069]/g, '')
    .replaceAll(/[أآٱ]/g, 'ا').replaceAll(/ی/g, 'ي').replaceAll(/ک/g, 'ك').replaceAll(/ؤ/g, 'و');

/// The way the name is in the list: without hamza, and with ه at the end.
const _key = (word) => word.replaceAll(/إ/g, 'ا').replaceAll(/[ئى]/g, 'ي').replaceAll(/ة/g, 'ه');

const _capital = (word) => word.length==0 ? word : word[0].toUpperCase() + word.substring(1);

/// Letter by letter; a short "a" is added where Arabic leaves the vowel out.
function _letters(word) {
  var out = '';
  var vowel = false; // the last sound was a vowel
  for (var i = 0; i < word.length; i++) {
    const c = word[i];
    const next = i + 1 < word.length ? word[i + 1] : '';
    const long = next == 'ا' || next == 'و' || next == 'ي' || next == 'ة' || next == 'ى';
    var sound = englishLetters[c] ?? '';
    if (c == 'ا' || c == 'ة' || c == 'ى') {
      if (!vowel && !(i == 0 && (next == 'و' || next == 'ي') && word.length > 2)) out += 'a';
      vowel = i > 0 || out != '';
      continue;
    } else if (c == 'إ') {
      out += next == 'ي' ? '' : 'i';
      vowel = out != '';
      continue;
    } else if (c == 'ع' || c == 'ئ') {
      if (!vowel && !long) { out += 'a'; vowel = true; } else if (c == 'ئ' && vowel && next != '') { out += 'e'; }
      continue;
    } else if (c == 'و' || c == 'ي') {
      const asConsonant = (i == 0 && !(next == '')) || vowel || next == 'ا' || next == 'ة' || next == 'ى' || (c == 'ي' && next == 'و');
      const afterFirst = i == 1 && word[0] == 'ا';
      if (!asConsonant || (afterFirst && !vowel)) {
        out += c == 'و' ? 'ou' : 'i';
        vowel = true;
        continue;
      }
      sound = c == 'و' ? 'w' : 'y';
    }
    if (sound == '') continue; // hamza and signs
    out += sound;
    const wasVowel = vowel;
    vowel = false;
    const lastNext = i + 2 == word.length;
    if (englishLetters[next] != null && (!wasVowel || lastNext) && !(wasVowel && lastNext && sound == 'n')) {
      out += 'a';
      vowel = true;
    }
  }
  return out;
}

function _word(word) {
  const known = commonNames[_key(word)];
  if (known != null) return known;
  if (word.startsWith('عبدال') && word.length > 6) return `Abdoul ${_word(word.substring(5))}`;
  if (word.startsWith('ال') && word.length > 4) return `Al-${_word(word.substring(2))}`;
  return _capital(_letters(word));
}

/// [name] in English letters. Names that are already in English letters stay exactly as they are.
function inEnglishLetters(name) {
  if (!hasArabic(name)) return name;
  const words = westernDigits(_plain(name)).replaceAll(/[،؛]/g, ',').trim().split(/[\s\u00A0]+/g);
  const out = [];
  for (var i = 0; i < words.length; i++) {
    const w = words[i];
    if (i + 1 < words.length) {
      const both = commonNames[_key(w + words[i + 1])];
      if (both != null && (w == 'عبد' || w == 'ابو' || w == 'نور' || w == 'صلاح')) { out.push(both); i++; continue; }
      if (w == 'عبد' && words[i + 1].startsWith('ال') && words[i + 1].length > 4) {
        out.push(`Abdoul ${_word(words[i + 1].substring(2))}`); i++; continue;
      }
    }
    if (!hasArabic(w)) { out.push(w); continue; }
    const parts = []; // Al-Amin, (Baba)
    for (const p of w.split('-')) {
      const bare = p.replaceAll(/[(),.]/g, '');
      parts.push(bare == p ? _word(p) : p.replaceAll(bare, _word(bare)));
    }
    out.push(parts.join('-'));
  }
  return out.filter((x) => x != '').join(' ');
}

// ---------------------------------------------------------------------------
// The other way: a name in English letters, written in Arabic letters for somebody who reads Arabic.

/// Other usual spellings of the same names (small letters).
const _otherSpellings = {
  'muhammad': 'محمد', 'mohammed': 'محمد', 'mohamed': 'محمد', 'mohammad': 'محمد', 'mohamad': 'محمد', 'muhamed': 'محمد', 'momodou': 'مودو', 'ibrahim': 'إبراهيم', 'ebrahim': 'إبراهيم', 'ibrahima': 'إبراهيما',
  'usman': 'عثمان', 'ousmane': 'عثمان', 'othman': 'عثمان', 'umar': 'عمر', 'oumar': 'عمر', 'aliou': 'عليو', 'aliyu': 'عليو', 'hasan': 'حسن', 'husain': 'حسين', 'ousainou': 'حسينو',
  'abdullah': 'عبد الله', 'abdoullah': 'عبد الله', 'abdulai': 'عبد الله', 'abdul': 'عبد', 'abdoul': 'عبد', 'abdurahman': 'عبد الرحمن', 'abdulrahman': 'عبد الرحمن', 'abdourahmane': 'عبد الرحمن',
  'abubakar': 'أبو بكر', 'abubakr': 'أبو بكر', 'aboubacar': 'أبو بكر', 'bubacar': 'بوبكر', 'boubacar': 'بوبكر', 'ismail': 'إسماعيل', 'ismael': 'إسماعيل', 'yusuf': 'يوسف', 'youssouf': 'يوسف', 'yousef': 'يوسف', 'yousuf': 'يوسف', 'yaya': 'يحيى', 'moussa': 'موسى',
  'essa': 'عيسى', 'issa': 'عيسى', 'eisa': 'عيسى', 'suleiman': 'سليمان', 'sulaiman': 'سليمان', 'souleymane': 'سليمان', 'dauda': 'داود', 'dawood': 'داود', 'david': 'داود', 'idris': 'إدريس', 'alhaji': 'الحاج', 'alagie': 'الحاج', 'alhaj': 'الحاج', 'mustafa': 'مصطفى', 'moustapha': 'مصطفى',
  'said': 'سعيد', 'saidou': 'سعيدو', 'seedy': 'سيدي', 'malik': 'مالك', 'yakubu': 'يعقوب', 'yaqub': 'يعقوب', 'babucarr': 'بابكر', 'babacar': 'بابكر', 'boubakar': 'بوبكر', 'harouna': 'هارونا', 'mam': 'مام',
  'fatimah': 'فاطمة', 'fatma': 'فاطمة', 'fatoumata': 'فاتوماتا', 'fatumata': 'فاتوماتا', 'fatmata': 'فاتوماتا', 'maryam': 'مريم', 'miriam': 'مريم', 'aishatou': 'عائشتو', 'aissatou': 'عائشتو', 'aicha': 'عائشة', 'ayesha': 'عائشة', 'khadijah': 'خديجة', 'khadijatou': 'خديجتو', 'kadijatou': 'خديجتو', 'aminatta': 'أميناتا',
  'haddy': 'هادي', 'ndeye': 'نداي', 'rohey': 'روحي', 'ramatoulaye': 'راماتولاي', 'hawa': 'حواء', 'zeinab': 'زينب', 'zaynab': 'زينب', 'lamine': 'الأمين', 'jaiteh': 'جايتي', 'jabbie': 'جابي', 'jabang': 'جابانغ', 'joof': 'جوف', 'jeng': 'جينغ', 'gomez': 'غوميز', 'mendy': 'ميندي', 'correa': 'كوريا', 'john': 'جون', 'johnson': 'جونسون', 'michael': 'مايكل', 'grace': 'غريس', 'peter': 'بيتر', 'joseph': 'جوزيف', 'james': 'جيمس', 'emmanuel': 'إيمانويل', 'george': 'جورج', 'touré': 'توري', 'toure': 'توري', 'cissé': 'سيسي', 'cisse': 'سيسي', 'ba': 'باه', 'sow': 'سو', 'njai': 'انجاي', 'saho': 'ساهو', 'saine': 'ساين', 'senghore': 'سنغور', 'jaw': 'جاو', 'sey': 'سي',
};

/// The proper Arabic spelling of names that are in the list without hamza and with ه.
const _properArabic = {
  'احمد': 'أحمد', 'احمدو': 'أحمدو', 'امادو': 'أمادو', 'الامين': 'الأمين', 'امين': 'أمين', 'مصطفي': 'مصطفى', 'ابراهيم': 'إبراهيم', 'ابراهيما': 'إبراهيما', 'اسماعيل': 'إسماعيل', 'ادريس': 'إدريس', 'ادم': 'آدم', 'اداما': 'أداما', 'موسي': 'موسى', 'عيسي': 'عيسى', 'يحيي': 'يحيى',
  'ابوبكر': 'أبو بكر', 'ابو': 'أبو', 'انس': 'أنس', 'ايوب': 'أيوب', 'اسامه': 'أسامة', 'مومن': 'مؤمن', 'امل': 'أمل', 'اسيا': 'آسيا', 'اسماء': 'أسماء', 'ايساتو': 'إيساتو', 'اميناتا': 'أميناتا', 'ليلي': 'ليلى', 'سلمي': 'سلمى', 'ندي': 'ندى', 'هدي': 'هدى', 'مني': 'منى', 'عايشه': 'عائشة',
  'عبدالله': 'عبد الله', 'عبدالرحمن': 'عبد الرحمن', 'عبدالرحيم': 'عبد الرحيم', 'عبدالقادر': 'عبد القادر', 'عبدالعزيز': 'عبد العزيز', 'عبدالكريم': 'عبد الكريم', 'نورالدين': 'نور الدين', 'صلاحالدين': 'صلاح الدين',
  'فاطمه': 'فاطمة', 'خديجه': 'خديجة', 'امينه': 'أمينة', 'امنه': 'آمنة', 'حليمه': 'حليمة', 'ساره': 'سارة', 'سارا': 'سارة', 'سيره': 'سيرة', 'رقيه': 'رقية', 'رحمه': 'رحمة', 'نفيسه': 'نفيسة', 'نوره': 'نورة', 'سميه': 'سمية', 'صفيه': 'صفية', 'ميمونه': 'ميمونة', 'حمزه': 'حمزة', 'خليفه': 'خليفة', 'ساميه': 'سامية', 'هبه': 'هبة', 'جميله': 'جميلة', 'حسنه': 'حسنة', 'لطيفه': 'لطيفة', 'عثمانه': 'عثمانة',
};

/// Sounds in English letters, the long ones first.
const _arabicSounds = {
  'sch': 'ش', 'sh': 'ش', 'ch': 'تش', 'kh': 'خ', 'th': 'ث', 'dh': 'ذ', 'gh': 'غ', 'ph': 'ف', 'ck': 'ك', 'ou': 'و', 'oo': 'و', 'ow': 'و', 'aw': 'او', 'ee': 'ي', 'ea': 'ي', 'ie': 'ي', 'ei': 'ي', 'ey': 'ي', 'ai': 'اي', 'ay': 'اي', 'oe': 'و', 'aa': 'ا', 'ny': 'ني',
  'a': 'ا', 'b': 'ب', 'c': 'ك', 'd': 'د', 'e': 'ي', 'f': 'ف', 'g': 'غ', 'h': 'ه', 'i': 'ي', 'j': 'ج', 'k': 'ك', 'l': 'ل', 'm': 'م', 'n': 'ن', 'o': 'و', 'p': 'ب', 'q': 'ق', 'r': 'ر', 's': 'س', 't': 'ت', 'u': 'و', 'v': 'ف', 'w': 'و', 'x': 'كس', 'y': 'ي', 'z': 'ز',
  'é': 'ي', 'è': 'ي', 'ê': 'ي', 'ë': 'ي', 'ï': 'ي', 'î': 'ي', 'ô': 'و', 'û': 'و', 'à': 'ا', 'â': 'ا', 'ç': 'س', 'ñ': 'ني',
};

function _arabicWord(word) {
  const w = word.toLowerCase().replaceAll(/['’`]/g, '');
  const other = _otherSpellings[w];
  if (other != null) return other;
  for (const e of Object.entries(commonNames).map(([key,value])=>({key,value}))) {
    if (e.value.toLowerCase() == w) return _properArabic[e.key] ?? e.key;
  }
  var out = '';
  var i = 0;
  while (i < w.length) {
    if (i > 0 && w[i] == w[i - 1] && !'aeiou'.includes(w[i])) { i++; continue; } // ll = l
    if (w[i] == 'h' && i > 0 && i == w.length - 1 && 'aeiou'.includes(w[i - 1])) break; // Ceesayh
    if (w[i] == 'c' && i + 1 < w.length && 'eiy'.includes(w[i + 1])) { out += 'س'; i++; continue; }
    var sound = '';
    var used = 1;
    for (var n = 3; n > 0; n--) {
      if (i + n > w.length) continue;
      const found = _arabicSounds[w.substring(i, i + n)];
      if (found != null) { sound = found; used = n; break; }
    }
    if (i == 0 && 'ei'.includes(w[0])) {
      sound = sound == 'ي' && used == 2 ? 'إي' : 'إ';
    } else if (i == 0 && 'ou'.includes(w[0])) {
      sound = 'أو';
    } else if (i == 0 && w[0] == 'a') {
      sound = `أ${sound.substring(1)}`;
    }
    out += sound;
    i += used;
  }
  return out;
}

/// [name] in Arabic letters: Fatou Ceesay = فاتو سيسي.
const inArabicLetters = (name) => name.trim().split(/\s+/g)
    .map((w) => w.split('-').map((p) => /[A-Za-zÀ-ÿ]/.test(p) ? _arabicWord(p.replaceAll(/[(),.]/g, '')) : p).join('-'))
    .filter((w) => w != '').join(' ');

Object.assign(window, { hasArabic, westernDigits, inEnglishLetters, inArabicLetters });
})();
