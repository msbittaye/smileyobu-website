import 'i18n/material.dart';

/// "Quick answers": the questions people ask most, answered at once and without a robot that guesses.
/// The same facts as on smileyobu.com; when a price or a rule changes, change it in both places.
/// Each text stands here in English, French and Arabic.
class HelpAnswer {
  const HelpAnswer(this.question, this.answer, [this.words = '']);
  final List<String> question, answer;
  /// More words for the search box.
  final String words;
}

const helpAnswers = <(List<String>, List<HelpAnswer>)>[
  (['Sending a package', 'Envoyer un colis', 'إرسال طرد'], [
    HelpAnswer([
      'What do the ticks in the chat mean?',
      'Que veulent dire les coches dans le chat ?',
      'ماذا تعني علامات الصح في المحادثة؟',
    ], [
      'One tick: your message is sent. Two ticks: it has reached the app of the other person. Two light blue ticks: the other person has opened the chat. If the app of the other person is closed, one tick can stay until it is opened again.',
      'Une coche : votre message est envoyé. Deux coches : il est arrivé dans l\'application de l\'autre personne. Deux coches bleu clair : l\'autre personne a ouvert le chat. Si son application est fermée, une seule coche peut rester jusqu\'à ce qu\'elle l\'ouvre.',
      'علامة واحدة: تم إرسال رسالتك. علامتان: وصلت إلى تطبيق الشخص الآخر. علامتان بالأزرق الفاتح: فتح الشخص الآخر المحادثة. إذا كان تطبيقه مغلقًا فقد تبقى علامة واحدة حتى يفتحه.',
    ], 'tick message read delivered sent blue seen'),
    HelpAnswer([
      'Where is my package?',
      'Où est mon colis ?',
      'أين طردي؟',
    ], [
      'Open My deliveries and tap the delivery. You see each step, and the rider live on the map after a rider has accepted. You can call the rider or write to him there.',
      'Ouvrez Mes livraisons et touchez la livraison. Vous voyez chaque étape et, dès qu\'un livreur a accepté, sa position en direct sur la carte. Vous pouvez l\'appeler ou lui écrire.',
      'افتح «توصيلاتي» واضغط على التوصيل. سترى كل خطوة، وموقع السائق مباشرة على الخريطة بعد أن يقبل الطلب. يمكنك الاتصال به أو مراسلته من هناك.',
    ], 'track follow late'),
    HelpAnswer([
      'No rider has accepted yet. What now?',
      'Aucun livreur n\'a encore accepté. Que faire ?',
      'لم يقبل أي سائق بعد. ماذا أفعل؟',
    ], [
      'You do not have to book again. SmileYobu Dispatch can see your booking and will search again. You can also cancel free of charge.',
      'Vous n\'avez pas besoin de réserver à nouveau. L\'équipe SmileYobu voit votre réservation et relancera la recherche. Vous pouvez aussi annuler gratuitement.',
      'لا حاجة إلى الحجز مرة أخرى. فريق SmileYobu يرى حجزك وسيبحث من جديد. يمكنك أيضًا الإلغاء مجانًا.',
    ], 'no rider available waiting'),
    HelpAnswer([
      'I paid, but the app does not show it',
      'J\'ai payé, mais l\'application ne l\'affiche pas',
      'دفعت لكن التطبيق لا يعرض ذلك',
    ], [
      'Please wait a few minutes and do not pay a second time. If it still says that it is not paid, write to us here with the delivery code, the time, and the wallet or card you used. Never send us your PIN or your card number.',
      'Attendez quelques minutes et ne payez pas une deuxième fois. Si la livraison reste indiquée comme non payée, écrivez-nous ici avec le code de la livraison, l\'heure et le portefeuille ou la carte utilisés. Ne nous envoyez jamais votre code PIN ni votre numéro de carte.',
      'انتظر بضع دقائق ولا تدفع مرة ثانية. إذا بقي التوصيل غير مدفوع، فاكتب إلينا هنا مع رمز التوصيل والوقت والمحفظة أو البطاقة التي استخدمتها. لا ترسل إلينا أبدًا رقمك السري أو رقم بطاقتك.',
    ], 'payment failed wave not paid'),
    HelpAnswer([
      'Where do you deliver?',
      'Où livrez-vous ?',
      'أين توصّلون؟',
    ], [
      'Banjul, Kanifing Municipality and West Coast Region (except Foni). If the pickup or drop-off is outside this area, the app tells you before you book.',
      'À Banjul, dans la municipalité de Kanifing et dans la West Coast Region (sauf Foni). Si la collecte ou la livraison est en dehors de cette zone, l\'application vous le dit avant la réservation.',
      'في بانجول وبلدية كانيفينغ وإقليم الساحل الغربي (باستثناء فوني). إذا كان مكان الاستلام أو التسليم خارج هذه المنطقة، يخبرك التطبيق قبل الحجز.',
    ], 'Brikama Serrekunda Serekunda Bakau Banjul Kanifing Lamin Sukuta Brufut Gunjur Tanji Bijilo Kololi Kombo area region coverage Foni'),
    HelpAnswer([
      'How much does a delivery cost?',
      'Combien coûte une livraison ?',
      'كم تكلفة التوصيل؟',
    ], [
      'A delivery costs D80 for the first 2 km, then D20 for each extra km. For example, 3 km costs D100 and 6 km costs D160. Each extra drop-off in the same booking adds D50, plus D20 per km from the stop before. You see the exact price in the app before you book – there are no hidden charges.',
      'Une livraison coûte D80 pour les 2 premiers km, puis D20 pour chaque km en plus. Par exemple, 3 km coûtent D100 et 6 km coûtent D160. Chaque livraison en plus dans la même réservation ajoute D50, plus D20 par km depuis l\'arrêt précédent. Vous voyez le prix exact dans l\'application avant de réserver – sans frais cachés.',
      'سعر التوصيل D80 لأول 2 كم، ثم D20 لكل كيلومتر إضافي. مثلًا، سعر 3 كم هو D100 وسعر 6 كم هو D160. وكل مكان تسليم إضافي في الحجز نفسه يضيف D50، مع D20 لكل كيلومتر من المحطة السابقة. ترى السعر الدقيق في التطبيق قبل الحجز – بدون رسوم خفية.',
    ], 'price fee charge cost dalasi expensive cheap km kilometre tarif coût ثمن رسوم'),
    HelpAnswer([
      'How do I pay?',
      'Comment payer ?',
      'كيف أدفع؟',
    ], [
      'Cash, mobile money (Wave, Yonna, APS, Afrimoney and more) or Bank Card (Visa and Mastercard). Mobile money and bank cards are paid online straight away when you book. Cash is paid to the rider – you choose at the pickup or at the drop-off. You can change how you pay until the delivery is paid.',
      'En espèces, par mobile money (Wave, Yonna, APS, Afrimoney et autres) ou par carte bancaire (Visa et Mastercard). Le mobile money et les cartes sont payés en ligne dès la réservation. Les espèces sont remises au livreur – à la collecte ou à la livraison, selon votre choix. Vous pouvez changer de mode de paiement tant que la livraison n\'est pas payée.',
      'نقدًا أو بالمحفظة الإلكترونية (Wave وYonna وAPS وAfrimoney وغيرها) أو بالبطاقة البنكية (Visa وMastercard). تُدفع المحفظة الإلكترونية والبطاقة عبر الإنترنت فور الحجز. ويُدفع النقد للسائق – عند الاستلام أو عند التسليم حسب اختيارك. يمكنك تغيير طريقة الدفع ما دام التوصيل غير مدفوع.',
    ], 'pay payment Wave Afrimoney APS NAFA Yonna QMoney card Visa Mastercard mobile money cash كاش نقد فلوس argent liquide'),
    HelpAnswer([
      'Can the rider pay the shop for me?',
      'Le livreur peut-il payer le magasin pour moi ?',
      'هل يمكن للسائق أن يدفع للمتجر عني؟',
    ], [
      'Yes, up to D1,000. Choose "Bring it to me" and say how much it costs. You send the money to the rider first, or you pay him back in cash when he brings it. The rider sees this before he accepts and may say no. This money is separate from the delivery price. If you pay him back at the door, you cannot cancel in the app once he is at the shop.',
      'Oui, jusqu\'à D1,000. Choisissez « Apportez-le-moi » et indiquez le prix. Vous envoyez d\'abord l\'argent au livreur, ou vous le remboursez en espèces quand il l\'apporte. Le livreur le voit avant d\'accepter et peut refuser. Cet argent est séparé du prix de la livraison. Si vous le remboursez à la porte, vous ne pouvez plus annuler dans l\'application une fois qu\'il est au magasin.',
      'نعم، حتى D1,000. اختر «أحضروه لي» واكتب الثمن. ترسل المال إلى السائق أولًا، أو تعيده إليه نقدًا عندما يحضره. يرى السائق ذلك قبل أن يقبل ويمكنه أن يرفض. هذا المال منفصل عن سعر التوصيل. إذا كنت ستعيد المال عند الباب، فلا يمكنك الإلغاء في التطبيق بعد وصوله إلى المتجر.',
    ], 'shop restaurant food buy pay goods refund rider money magasin restaurant acheter متجر مطعم شراء'),
    HelpAnswer([
      'Do I have to be at home to send or receive?',
      'Dois-je être chez moi pour envoyer ou recevoir ?',
      'هل يجب أن أكون في البيت للإرسال أو الاستلام؟',
    ], [
      'No. Someone else can hand over or receive the package. Add their name and phone number when you book. If you or the receiver agree, the rider can hand it to another person and records who received it.',
      'Non. Une autre personne peut remettre ou recevoir le colis. Ajoutez son nom et son numéro de téléphone lors de la réservation. Si vous ou le destinataire êtes d\'accord, le livreur peut le remettre à une autre personne et note qui l\'a reçu.',
      'لا. يمكن لشخص آخر تسليم الطرد أو استلامه. أضف اسمه ورقم هاتفه عند الحجز. إذا وافقت أنت أو المستلم، يمكن للسائق تسليمه إلى شخص آخر ويسجّل من استلمه.',
    ], 'home away someone else neighbour'),
    HelpAnswer([
      'Can I send it to someone without the app?',
      'Puis-je envoyer à quelqu\'un qui n\'a pas l\'application ?',
      'هل يمكنني الإرسال إلى شخص ليس لديه التطبيق؟',
    ], [
      'Yes. The receiver does not need the app. You can share a live tracking link with them by WhatsApp or SMS.',
      'Oui. Le destinataire n\'a pas besoin de l\'application. Vous pouvez partager avec lui un lien de suivi en direct par WhatsApp ou SMS.',
      'نعم. لا يحتاج المستلم إلى التطبيق. يمكنك مشاركة رابط تتبع مباشر معه عبر واتساب أو SMS.',
    ], ''),
    HelpAnswer([
      'How long will the rider wait?',
      'Combien de temps le livreur attend-il ?',
      'كم ينتظر السائق؟',
    ], [
      'Up to 10 minutes free at the pickup. At the drop-off the rider calls the receiver and the sender. If nobody can take the package, the rider goes on.',
      'Jusqu\'à 10 minutes gratuitement à la collecte. À la livraison, le livreur appelle le destinataire et l\'expéditeur. Si personne ne peut prendre le colis, le livreur continue sa route.',
      'حتى 10 دقائق مجانًا في مكان الاستلام. وعند التسليم يتصل السائق بالمستلم والمرسل. إذا لم يستطع أحد استلام الطرد، يواصل السائق طريقه.',
    ], 'wait waiting late'),
    HelpAnswer([
      'What if the receiver is not there?',
      'Et si le destinataire n\'est pas là ?',
      'ماذا لو لم يكن المستلم موجودًا؟',
    ], [
      'You choose in the app: get the package back for free, or let the rider try once more for an extra charge based on the distance. The delivery price is not refunded.',
      'Vous choisissez dans l\'application : récupérer le colis gratuitement, ou laisser le livreur réessayer une fois avec un supplément selon la distance. Le prix de la livraison n\'est pas remboursé.',
      'تختار في التطبيق: استعادة الطرد مجانًا، أو أن يحاول السائق مرة أخرى برسوم إضافية حسب المسافة. لا يُسترد سعر التوصيل.',
    ], 'not available absent return returned second try again not home refund remboursement استرداد'),
    HelpAnswer([
      'Can I cancel?',
      'Puis-je annuler ?',
      'هل يمكنني الإلغاء؟',
    ], [
      'Yes, free of charge until the rider has collected the package. If you already paid by mobile money or card, the money goes back automatically.',
      'Oui, gratuitement tant que le livreur n\'a pas collecté le colis. Si vous avez déjà payé par mobile money ou par carte, l\'argent est remboursé automatiquement.',
      'نعم، مجانًا حتى يستلم السائق الطرد. إذا دفعت بالمحفظة الإلكترونية أو بالبطاقة، يعود المبلغ إليك تلقائيًا.',
    ], 'cancel refund money back remboursement استرداد إلغاء'),
    HelpAnswer([
      'What if I gave the wrong address?',
      'Et si j\'ai donné une mauvaise adresse ?',
      'ماذا لو أعطيت عنوانًا خاطئًا؟',
    ], [
      'The rider can correct it in the app. Close by, the price stays the same. If the trip gets longer, you approve the new price first. If it gets shorter, you pay less automatically.',
      'Le livreur peut la corriger dans l\'application. Si c\'est tout près, le prix reste le même. Si le trajet devient plus long, vous acceptez d\'abord le nouveau prix. S\'il devient plus court, vous payez automatiquement moins.',
      'يمكن للسائق تصحيحه في التطبيق. إذا كان قريبًا يبقى السعر كما هو. إذا أصبح الطريق أطول توافق أولًا على السعر الجديد. وإذا أصبح أقصر تدفع أقل تلقائيًا.',
    ], 'wrong address location pin change price refund remboursement استرداد'),
    HelpAnswer([
      'What can\'t I send?',
      'Que ne puis-je pas envoyer ?',
      'ما الذي لا يمكنني إرساله؟',
    ], [
      'Weapons, drugs, anything illegal, flammable or explosive items, live animals, large amounts of cash or valuables, and anything too big or heavy for a motorbike. The rider may refuse a package that looks unsafe or badly packed.',
      'Les armes, les drogues, tout ce qui est illégal, les objets inflammables ou explosifs, les animaux vivants, les grosses sommes d\'argent ou objets de valeur, et tout ce qui est trop grand ou trop lourd pour une moto. Le livreur peut refuser un colis qui semble dangereux ou mal emballé.',
      'الأسلحة والمخدرات وكل ما هو غير قانوني، والمواد القابلة للاشتعال أو الانفجار، والحيوانات الحية، والمبالغ النقدية الكبيرة أو الأشياء الثمينة، وكل ما هو كبير أو ثقيل جدًا على الدراجة. يمكن للسائق رفض طرد يبدو غير آمن أو سيئ التغليف.',
    ], ''),
    HelpAnswer([
      'Can I send food, documents or fragile items?',
      'Puis-je envoyer de la nourriture, des documents ou des objets fragiles ?',
      'هل يمكنني إرسال طعام أو وثائق أو أشياء قابلة للكسر؟',
    ], [
      'Yes – documents, phones, clothes, small electronics, packed food and more. Mark fragile items as fragile when booking and pack them well.',
      'Oui : documents, téléphones, vêtements, petits appareils électroniques, nourriture emballée et plus encore. Indiquez « fragile » lors de la réservation et emballez bien les objets fragiles.',
      'نعم: الوثائق والهواتف والملابس والأجهزة الإلكترونية الصغيرة والطعام المغلّف وغيرها. حدّد الأشياء القابلة للكسر عند الحجز وغلّفها جيدًا.',
    ], ''),
    HelpAnswer([
      'How do I know my package arrived?',
      'Comment savoir que mon colis est arrivé ?',
      'كيف أعرف أن طردي وصل؟',
    ], [
      'The rider takes a photo at the drop-off as proof of delivery, and you get a notification. You can see the photo in the app.',
      'Le livreur prend une photo à la livraison comme preuve, et vous recevez une notification. Vous pouvez voir la photo dans l\'application.',
      'يلتقط السائق صورة عند التسليم كإثبات، ويصلك إشعار. يمكنك رؤية الصورة في التطبيق.',
    ], ''),
    HelpAnswer([
      'What if my package is lost or damaged?',
      'Et si mon colis est perdu ou endommagé ?',
      'ماذا لو ضاع طردي أو تضرر؟',
    ], [
      'Contact us within 48 hours through the app or by email. We look into every case and agree fair compensation when the loss or damage happened in our care.',
      'Contactez-nous dans les 48 heures par l\'application ou par e-mail. Nous examinons chaque cas et convenons d\'une indemnisation juste lorsque la perte ou le dommage a eu lieu sous notre responsabilité.',
      'تواصل معنا خلال 48 ساعة عبر التطبيق أو البريد الإلكتروني. ننظر في كل حالة ونتفق على تعويض عادل إذا حدث الفقد أو الضرر وهو في عهدتنا.',
    ], 'lost damaged broken missing stolen compensation refund complaint remboursement استرداد مفقود مسروق'),
    HelpAnswer([
      'Can I schedule a delivery for later?',
      'Puis-je programmer une livraison pour plus tard ?',
      'هل يمكنني تحديد موعد لاحق للتوصيل؟',
    ], [
      'Yes, from 1 hour to 7 days ahead, between 05:00 and 01:00 at night.',
      'Oui, de 1 heure à 7 jours à l\'avance, entre 05:00 et 01:00 du matin.',
      'نعم، من ساعة واحدة إلى 7 أيام مسبقًا، بين 05:00 صباحًا و01:00 ليلًا.',
    ], 'schedule later tomorrow time book ahead'),
    HelpAnswer([
      'When are you open?',
      'Quels sont vos horaires ?',
      'ما هي ساعات عملكم؟',
    ], [
      'Every day from 05:00 to 01:00 at night, also on holidays. While we are closed you can already book for later. A delivery that has started is always finished.',
      'Tous les jours de 05:00 à 01:00 du matin, aussi les jours de fête. Pendant la fermeture, vous pouvez déjà réserver pour plus tard. Une livraison commencée est toujours terminée.',
      'كل يوم من 05:00 صباحًا حتى 01:00 ليلًا، وأيضًا في الأعياد. وأثناء الإغلاق يمكنك الحجز لوقت لاحق. ونكمل دائمًا كل توصيل بدأ.',
    ], 'open opening closing closed hours time night holiday Tobaski Koriteh horaire ouvert fermé مفتوح مغلق'),
    HelpAnswer([
      'Can I send packages to several places in one booking?',
      'Puis-je envoyer des colis à plusieurs endroits en une seule réservation ?',
      'هل يمكنني إرسال طرود إلى عدة أماكن في حجز واحد؟',
    ], [
      'Yes – up to 3 drop-offs from the same pickup, if they are in roughly the same direction. The app puts them in the best order, and each receiver gets their package with its own proof of delivery. Each extra drop-off adds a charge, shown before you book. The sender pays for the whole trip, online or in cash at the pickup.',
      'Oui – jusqu\'à 3 livraisons depuis la même collecte, si elles sont à peu près dans la même direction. L\'application les met dans le meilleur ordre, et chaque destinataire reçoit son colis avec sa propre preuve de livraison. Chaque livraison en plus ajoute un supplément, affiché avant la réservation. L\'expéditeur paie toute la course, en ligne ou en espèces à la collecte.',
      'نعم – حتى 3 أماكن تسليم من مكان استلام واحد، إذا كانت في الاتجاه نفسه تقريبًا. يرتبها التطبيق بأفضل ترتيب، ويتسلم كل مستلم طرده مع إثبات تسليم خاص به. كل مكان إضافي يزيد رسومًا صغيرة تظهر قبل الحجز. يدفع المرسل ثمن الرحلة كلها، عبر الإنترنت أو نقدًا عند الاستلام.',
    ], 'several multiple drop-offs destinations places packages orders business food restaurant shop'),
    HelpAnswer([
      'Is my rider safe and trustworthy?',
      'Mon livreur est-il sûr et digne de confiance ?',
      'هل السائق آمن وموثوق؟',
    ], [
      'Every rider is checked: identity, and for motorbikes the driving licence and the documents of the motorbike. You see the rider\'s name, photo and motorbike plate, follow them live, and the app has a safety button with emergency numbers.',
      'Chaque livreur est vérifié : identité et, pour les motos, permis de conduire et papiers de la moto. Vous voyez le nom, la photo et la plaque de la moto du livreur, vous le suivez en direct, et l\'application a un bouton de sécurité avec les numéros d\'urgence.',
      'نتحقق من كل سائق: الهوية، وللدراجات النارية رخصة القيادة ووثائق الدراجة. ترى اسم السائق وصورته ولوحة دراجته، وتتابعه مباشرة، وفي التطبيق زر أمان فيه أرقام الطوارئ.',
    ], 'safety safe trust police emergency'),
  ]),
  (['Riders', 'Livreurs', 'السائقون'], [
    HelpAnswer([
      'How do I become a rider?',
      'Comment devenir livreur ?',
      'كيف أصبح سائقًا؟',
    ], [
      'Open Profile and tap Apply to ride. You must be 18 or older. For a motorbike you need a valid motorcycle driving licence; for your own bicycle you do not. SmileYobu checks every application.',
      'Ouvrez Profil et touchez la demande pour devenir livreur. Vous devez avoir au moins 18 ans. Pour une moto, il vous faut un permis moto valide ; pour votre propre vélo, non. SmileYobu vérifie chaque demande.',
      'افتح «الملف الشخصي» واضغط على طلب الانضمام كسائق. يجب أن يكون عمرك 18 سنة أو أكثر. للدراجة النارية تحتاج إلى رخصة قيادة سارية، أما لدراجتك الهوائية فلا. يتحقق SmileYobu من كل طلب.',
    ], 'apply job work'),
    HelpAnswer([
      'I am not Gambian. Can I ride?',
      'Je ne suis pas Gambien. Puis-je être livreur ?',
      'لست غامبيًا. هل يمكنني العمل كسائق؟',
    ], [
      'Yes, if you live and may work in The Gambia legally: you need a valid residence permit (non-Gambian ID card) and a work permit, plus a motorcycle driving licence.',
      'Oui, si vous avez le droit de vivre et de travailler en Gambie : il vous faut un permis de séjour valide (carte d\'identité pour non-Gambiens) et un permis de travail, ainsi qu\'un permis de conduire moto.',
      'نعم، إذا كنت تقيم وتعمل في غامبيا بشكل قانوني: تحتاج إلى تصريح إقامة سارٍ (بطاقة هوية لغير الغامبيين) وتصريح عمل ورخصة قيادة دراجة نارية.',
    ], 'foreigner foreign Senegalese Guinean residence permit work permit nationality'),
    HelpAnswer([
      'I don\'t have a motorbike. Can I still ride?',
      'Je n\'ai pas de moto. Puis-je quand même être livreur ?',
      'ليس لديّ دراجة. هل يمكنني العمل مع ذلك؟',
    ], [
      'You can use your own bicycle for short deliveries: up to 2 km to the pickup and up to 3 km to the drop-off. Or ask us about riding a SmileYobu motorbike; places are limited.',
      'Vous pouvez utiliser votre propre vélo pour les livraisons courtes : jusqu\'à 2 km pour la collecte et jusqu\'à 3 km pour la livraison. Ou demandez-nous à rouler avec une moto SmileYobu ; les places sont limitées.',
      'يمكنك استخدام دراجتك الهوائية للتوصيلات القصيرة: حتى 2 كم إلى مكان الاستلام وحتى 3 كم إلى مكان التسليم. أو اسألنا عن العمل بدراجة نارية من SmileYobu؛ العدد محدود.',
    ], ''),
    HelpAnswer([
      'How much can I earn?',
      'Combien puis-je gagner ?',
      'كم يمكنني أن أكسب؟',
    ], [
      'On your own motorbike or bicycle you keep 85% of every delivery fee and pay your own fuel and repairs. On a SmileYobu motorbike you get 30%, and SmileYobu provides the motorbike, fuel and maintenance. The app shows what you earn before you accept each offer, and your totals in Earnings.',
      'Avec votre propre moto ou vélo, vous gardez 85% du prix de chaque livraison et payez votre carburant et vos réparations. Avec une moto SmileYobu, vous recevez 30%, et SmileYobu fournit la moto, le carburant et l\'entretien. L\'application affiche votre gain avant que vous acceptiez chaque offre, et vos totaux dans Gains.',
      'بدراجتك النارية أو الهوائية الخاصة تحتفظ بنسبة 85% من سعر كل توصيل وتدفع الوقود والإصلاحات. وبدراجة SmileYobu تحصل على 30%، ويوفر SmileYobu الدراجة والوقود والصيانة. يعرض التطبيق ما ستكسبه قبل قبول كل عرض، ومجموع أرباحك في صفحة الأرباح.',
    ], 'earn earnings money salary pay commission percent share income'),
    HelpAnswer([
      'Can I choose my working hours?',
      'Puis-je choisir mes horaires ?',
      'هل يمكنني اختيار ساعات عملي؟',
    ], [
      'Yes. Go online when you want to receive offers and offline when you stop. We are open every day from 05:00 to 01:00 at night.',
      'Oui. Mettez-vous en ligne quand vous voulez recevoir des offres et hors ligne quand vous arrêtez. Nous sommes ouverts tous les jours de 05:00 à 01:00 du matin.',
      'نعم. اتصل عندما تريد تلقي العروض، واقطع الاتصال عندما تتوقف. نعمل كل يوم من 05:00 صباحًا حتى 01:00 ليلًا.',
    ], ''),
    HelpAnswer([
      'Do I have to accept every offer?',
      'Dois-je accepter toutes les offres ?',
      'هل يجب أن أقبل كل عرض؟',
    ], [
      'No, you can decline. But your acceptance rate counts: among riders near the pickup, the one with the higher rate is asked first. Requests you missed without internet do not count.',
      'Non, vous pouvez refuser. Mais votre taux d\'acceptation compte : parmi les livreurs proches du lieu de collecte, celui qui a le meilleur taux est demandé en premier. Les demandes manquées sans internet ne comptent pas.',
      'لا، يمكنك الرفض. لكن نسبة قبولك مهمة: من بين السائقين القريبين من مكان الاستلام، يُسأل أولًا صاحب النسبة الأعلى. الطلبات التي فاتتك بسبب انقطاع الإنترنت لا تُحتسب.',
    ], ''),
    HelpAnswer([
      'How do I get paid?',
      'Comment suis-je payé ?',
      'كيف أستلم أرباحي؟',
    ], [
      'On the last day of each month, to your mobile money wallet or bank account. If that day is a weekend or a public holiday, bank accounts are paid on the last working day before. The cash you collect from customers is handed in to SmileYobu every day; your earnings are paid separately.',
      'Le dernier jour de chaque mois, sur votre compte mobile money ou bancaire. Si ce jour est un week-end ou un jour férié, les comptes bancaires sont payés le dernier jour ouvrable avant. L\'argent liquide reçu des clients est remis à SmileYobu chaque jour ; vos gains sont payés séparément.',
      'في آخر يوم من كل شهر، إلى محفظتك الإلكترونية أو حسابك البنكي. إذا صادف ذلك اليوم عطلة نهاية الأسبوع أو عطلة رسمية، تُدفع الحسابات البنكية في آخر يوم عمل قبله. تُسلَّم النقود التي تستلمها من العملاء إلى SmileYobu كل يوم، وتُدفع أرباحك بشكل منفصل.',
    ], 'payout salary earnings wallet bank'),
  ]),
  (['Account and privacy', 'Compte et confidentialité', 'الحساب والخصوصية'], [
    HelpAnswer([
      'I do not get notifications',
      'Je ne reçois pas de notifications',
      'لا تصلني إشعارات',
    ], [
      'Open Profile in the app: it shows if notifications and location are on, with a button to switch them on. On an iPhone you can also open Settings → Notifications → SmileYobu. Please keep both on while you use SmileYobu.',
      'Ouvrez Profil dans l\'application : vous y voyez si les notifications et la position sont activées, avec un bouton pour les activer. Sur iPhone, vous pouvez aussi ouvrir Réglages → Notifications → SmileYobu. Gardez les deux activées quand vous utilisez SmileYobu.',
      'افتح «الملف الشخصي» في التطبيق: سترى هل الإشعارات والموقع مفعّلان، مع زر لتفعيلهما. على iPhone يمكنك أيضًا فتح الإعدادات ← الإشعارات ← SmileYobu. يرجى إبقاؤهما مفعّلين أثناء استخدام SmileYobu.',
    ], 'notification sound alert location'),
    HelpAnswer([
      'I forgot my password',
      'J\'ai oublié mon mot de passe',
      'نسيت كلمة المرور',
    ], [
      'On the sign-in page, tap “Forgot password?”. We send you an email with a link to choose a new one. If you signed up with Google or Apple, use that button instead: you have no SmileYobu password.',
      'Sur la page de connexion, touchez « Mot de passe oublié ? ». Nous vous envoyons un e-mail avec un lien pour en choisir un nouveau. Si vous vous êtes inscrit avec Google ou Apple, utilisez ce bouton : vous n\'avez pas de mot de passe SmileYobu.',
      'في صفحة تسجيل الدخول اضغط «نسيت كلمة المرور؟». سنرسل إليك بريدًا إلكترونيًا فيه رابط لاختيار كلمة جديدة. إذا سجّلت بحساب Google أو Apple فاستخدم ذلك الزر، فليست لديك كلمة مرور خاصة بـ SmileYobu.',
    ], 'password sign in login'),
    HelpAnswer([
      'How do I change my name or phone number?',
      'Comment changer mon nom ou mon numéro ?',
      'كيف أغيّر اسمي أو رقم هاتفي؟',
    ], [
      'Open Profile and change it there. Africell, QCell and Comium numbers have 9 digits now.',
      'Ouvrez Profil et modifiez-le. Les numéros Africell, QCell et Comium ont maintenant 9 chiffres.',
      'افتح «الملف الشخصي» وغيّره هناك. أرقام Africell وQCell وComium تتكون الآن من 9 أرقام.',
    ], 'profile number'),
    HelpAnswer([
      'Someone in the chat is rude or bothers me',
      'Quelqu\'un me dérange dans la messagerie',
      'شخص ما يزعجني في المحادثة',
    ], [
      'Open the chat, tap the three dots at the top, and choose “Report this person” or “Block this person”. In danger, call the police on 117.',
      'Ouvrez la messagerie, touchez les trois points en haut et choisissez de signaler ou de bloquer cette personne. En cas de danger, appelez la police au 117.',
      'افتح المحادثة واضغط النقاط الثلاث في الأعلى، ثم اختر الإبلاغ عن هذا الشخص أو حظره. في حالة الخطر اتصل بالشرطة على 117.',
    ], 'report block abuse harassment'),
    HelpAnswer([
      'Which languages can I use?',
      'Quelles langues puis-je utiliser ?',
      'ما اللغات التي يمكنني استخدامها؟',
    ], [
      'English, French and Arabic – in the app and on this website. Choose your language at the top of the page, or in the app on the first screen or in Profile. Notifications come in your language too. In the chat, “Translate” opens a message in Google Translate.',
      'Anglais, français et arabe – dans l\'application et sur ce site. Choisissez votre langue en haut de la page, ou dans l\'application sur le premier écran ou dans Profil. Les notifications arrivent aussi dans votre langue. Dans la discussion, « Traduire » ouvre un message dans Google Traduction.',
      'الإنجليزية والفرنسية والعربية – في التطبيق وعلى هذا الموقع. اختر لغتك في أعلى الصفحة، أو في التطبيق من الشاشة الأولى أو من الملف الشخصي. وتصلك الإشعارات بلغتك أيضًا. وفي المحادثة يفتح زر «ترجمة» الرسالة في ترجمة Google.',
    ], 'language languages English French Arabic Français langue العربية لغة translate translation'),
    HelpAnswer([
      'How do I sign up? Do I need an email address?',
      'Comment m\'inscrire ? Faut-il une adresse e-mail ?',
      'كيف أسجّل؟ هل أحتاج إلى بريد إلكتروني؟',
    ], [
      'You can sign up with an email address and a password, or with your Google account – then you do not need a new password. In the iPhone app you can also use your Apple ID.',
      'Vous pouvez vous inscrire avec une adresse e-mail et un mot de passe, ou avec votre compte Google – vous n\'avez alors pas besoin d\'un nouveau mot de passe. Dans l\'application iPhone, vous pouvez aussi utiliser votre identifiant Apple.',
      'يمكنك التسجيل ببريد إلكتروني وكلمة مرور، أو بحساب Google، وعندها لا تحتاج إلى كلمة مرور جديدة. وفي تطبيق iPhone يمكنك أيضًا استخدام Apple ID.',
    ], ''),
    HelpAnswer([
      'Who can see my phone number?',
      'Qui peut voir mon numéro de téléphone ?',
      'من يمكنه رؤية رقم هاتفي؟',
    ], [
      'Only your rider (during the delivery) and SmileYobu Dispatch. People you share a tracking link with do not see your phone number or the price.',
      'Seulement votre livreur (pendant la livraison) et l\'équipe SmileYobu. Les personnes avec qui vous partagez un lien de suivi ne voient ni votre numéro ni le prix.',
      'السائق فقط (أثناء التوصيل) وفريق SmileYobu. من تشارك معهم رابط التتبع لا يرون رقم هاتفك ولا السعر.',
    ], ''),
    HelpAnswer([
      'Can I delete my account?',
      'Puis-je supprimer mon compte ?',
      'هل يمكنني حذف حسابي؟',
    ], [
      'Yes, in the app (Profile → Request account deletion) or without the app. See Delete your account.',
      'Oui, dans l\'application (Profil → Demander la suppression du compte) ou sans l\'application. Voir Supprimer votre compte.',
      'نعم، في التطبيق (الملف الشخصي ← طلب حذف الحساب) أو بدون التطبيق. انظر حذف حسابك.',
    ], 'delete remove account data privacy'),
  ]),
];

/// The list with a search box. [top] stands above it.
class HelpAnswers extends StatefulWidget {
  const HelpAnswers({super.key, this.top});
  final String? top;
  @override
  State<HelpAnswers> createState() => _HelpAnswersState();
}

class _HelpAnswersState extends State<HelpAnswers> {
  String search = '';

  @override
  Widget build(BuildContext context) {
    Localizations.maybeLocaleOf(context); // shown again when the language changes
    final n = switch (AppLanguage.instance.code) { 'fr' => 1, 'ar' => 2, _ => 0 };
    final words = search.toLowerCase().replaceAll('parcel', 'package').split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    bool fits(HelpAnswer h) {
      final all = '${h.question[n]} ${h.answer[n]} ${h.words}'.toLowerCase();
      return words.every(all.contains);
    }
    final scheme = Theme.of(context).colorScheme;
    final found = [for (final (title, list) in helpAnswers) (title[n], list.where(fits).toList())]
        .where((g) => g.$2.isNotEmpty).toList();
    return ListView(padding: const EdgeInsets.all(16), keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag, children: [
      if (widget.top != null) Padding(padding: const EdgeInsets.only(bottom: 12),
        child: Text(widget.top!, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
      TextField(
        onChanged: (v) => setState(() => search = v),
        decoration: const InputDecoration(hintText: 'Search the questions', prefixIcon: Icon(Icons.search),
          border: OutlineInputBorder(), isDense: true)),
      if (found.isEmpty) const Padding(padding: EdgeInsets.all(20),
        child: Text('No question matches. Try another word, or write to us.', textAlign: TextAlign.center)),
      for (final (title, list) in found) ...[
        Padding(padding: const EdgeInsets.fromLTRB(4, 18, 4, 4),
          child: PlainText(title, style: TextStyle(fontWeight: FontWeight.bold, color: scheme.primary))),
        for (final h in list) ExpansionTile(
          key: ValueKey('${h.question[0]}-$n'),
          tilePadding: const EdgeInsets.symmetric(horizontal: 4),
          childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          title: PlainText(h.question[n], style: const TextStyle(fontWeight: FontWeight.w600)),
          children: [PlainText(h.answer[n])],
        ),
      ],
    ]);
  }
}

class HelpAnswersPage extends StatelessWidget {
  const HelpAnswersPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Quick answers')),
    body: SafeArea(child: Column(children: [
      const Expanded(child: HelpAnswers()),
      Padding(padding: const EdgeInsets.all(12), child: SizedBox(width: double.infinity, child: FilledButton.icon(
        icon: const Icon(Icons.chat_outlined),
        label: const Text('Not answered? Write to a person'),
        onPressed: () => Navigator.pop(context)))),
    ])),
  );
}
