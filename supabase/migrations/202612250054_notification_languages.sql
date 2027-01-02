-- SmileYobu · SQL 054: phone notifications in the language of each person: English, French or Arabic (owner, 25 Dec 2026).
-- Needs SQL 052 first. Run once in the SQL Editor. Safe to run again. No booking, price or payment changes.
-- To correct a translation: change it in the table public.spectrum_texts (columns fr and ar; keep every {}).

begin;

do $$
begin
  if to_regprocedure('public.spectrum_back_to(uuid)') is null then
    raise exception 'Please run SQL 052 first, then run this file again';
  end if;
end $$;

-- The language each person uses in the app.
create table if not exists public.app_languages (
  user_id uuid primary key references auth.users(id) on delete cascade,
  language text not null check (language in ('en', 'fr', 'ar')),
  updated_at timestamptz not null default now()
);
alter table public.app_languages enable row level security;   -- no policies: only through the function below
revoke all on public.app_languages from public, anon, authenticated;

create or replace function public.set_my_language(p_language text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or coalesce(p_language, '') not in ('en', 'fr', 'ar') then return; end if;
  insert into public.app_languages (user_id, language) values (auth.uid(), p_language)
  on conflict (user_id) do update set language = excluded.language, updated_at = now();
end;
$$;
revoke all on function public.set_my_language(text) from public, anon;
grant execute on function public.set_my_language(text) to authenticated;

-- The sentences of the notifications. {} = a name, number or amount.
create table if not exists public.spectrum_texts (en text primary key, fr text not null, ar text not null, pattern text);
alter table public.spectrum_texts enable row level security;   -- no policies: only used by the server
revoke all on public.spectrum_texts from public, anon, authenticated;
insert into public.spectrum_texts (en, fr, ar, pattern) values
  ('Earn D{}', 'Gagnez D{}', 'اكسب D{}', '^Earn D(.+?)$'),
  ('pickup {}', 'collecte {}', 'الاستلام {}', '^pickup (.+?)$'),
  ('answer within 2 minutes', 'répondez dans les 2 minutes', 'أجب خلال دقيقتين', null),
  ('Your rider application', 'Votre candidature de livreur', 'طلبك للعمل كسائق', null),
  ('Approved!', 'Acceptée !', 'تم القبول!', null),
  ('Open Profile in SmileYobu to start as a rider.', 'Ouvrez Profil dans SmileYobu pour commencer comme livreur.', 'افتح «الملف الشخصي» في SmileYobu لتبدأ كسائق.', null),
  ('SmileYobu asked for some changes.', 'SmileYobu demande quelques modifications.', 'طلب SmileYobu بعض التعديلات.', null),
  ('Your application was not accepted.', 'Votre candidature n''a pas été acceptée.', 'لم يُقبل طلبك.', null),
  ('Your rider has arrived', 'Votre livreur est arrivé', 'وصل السائق', null),
  ('Your rider is at the destination', 'Votre livreur est à destination', 'السائق في الوجهة', null),
  ('Payment received', 'Paiement reçu', 'تم استلام الدفع', null),
  ('D{} paid (TEST).', 'D{} payés (TEST).', 'تم دفع D{} (تجربة).', '^D(.+?) paid \(TEST\)\.$'),
  ('We are now looking for a rider.', 'Nous cherchons maintenant un livreur.', 'نبحث الآن عن سائق.', null),
  ('Try the recipient again', 'Réessayez chez le destinataire', 'حاول مع المستلم مرة أخرى', null),
  ('You paid twice – refund on its way', 'Vous avez payé deux fois – remboursement en cours', 'دفعت مرتين – المبلغ في طريق العودة إليك', null),
  ('Drop-off cancelled', 'Livraison annulée', 'أُلغي مكان التسليم', null),
  ('The customer cancelled {}', 'Le client a annulé {}', 'ألغى العميل {}', '^The customer cancelled (.+?)$'),
  ('SmileYobu Dispatch cancelled {}', 'L''équipe SmileYobu a annulé {}', 'ألغى فريق SmileYobu {}', '^SmileYobu Dispatch cancelled (.+?)$'),
  ('Do not deliver this parcel – ask Dispatch what to do with it.', 'Ne livrez pas ce colis – demandez à l''équipe SmileYobu quoi en faire.', 'لا توصّل هذا الطرد – اسأل فريق SmileYobu ماذا تفعل به.', null),
  ('Do not go to the pickup – you are free for a new delivery.', 'N''allez pas à la collecte – vous êtes libre pour une nouvelle livraison.', 'لا تذهب إلى مكان الاستلام – أنت متاح لتوصيل جديد.', null),
  ('Payment changed', 'Paiement modifié', 'تغيّرت طريقة الدفع', null),
  ('The customer will now pay: {}.', 'Le client paiera maintenant : {}.', 'سيدفع العميل الآن: {}.', '^The customer will now pay: (.+?)\.$'),
  ('How was your delivery?', 'Comment s''est passée votre livraison ?', 'كيف كان التوصيل؟', null),
  ('Arriving soon', 'Bientôt là', 'يصل قريبًا', null),
  ('{} is nearby and will be at the pickup in a moment.', '{} est tout près et arrive au lieu de collecte.', '{} قريب وسيصل إلى مكان الاستلام بعد لحظات.', '^(.+?) is nearby and will be at the pickup in a moment\.$'),
  ('{} is nearby with the parcel.', '{} est tout près avec le colis.', '{} قريب ومعه الطرد.', '^(.+?) is nearby with the parcel\.$'),
  ('Please let the recipient know.', 'Prévenez le destinataire.', 'يرجى إخبار المستلم.', null),
  ('Cash payment: please have D{} ready – the exact amount if you can.', 'Paiement en espèces : préparez D{} – le montant exact si possible.', 'الدفع نقدًا: يرجى تجهيز D{} – المبلغ بالضبط إن أمكن.', '^Cash payment: please have D(.+?) ready – the exact amount if you can\.$'),
  ('Cash payment at drop-off: D{} – the exact amount if possible.', 'Paiement en espèces à la livraison : D{} – le montant exact si possible.', 'الدفع نقدًا عند التسليم: D{} – المبلغ بالضبط إن أمكن.', '^Cash payment at drop-off: D(.+?) – the exact amount if possible\.$'),
  ('Lower price – part refund on its way', 'Prix plus bas – remboursement partiel en cours', 'سعر أقل – جزء من المبلغ في طريق العودة إليك', null),
  ('Lower price', 'Prix plus bas', 'سعر أقل', null),
  ('SmileYobu will return the D{} you paid extra.', 'SmileYobu vous rendra les D{} payés en trop.', 'سيعيد إليك SmileYobu المبلغ الزائد D{}.', '^SmileYobu will return the D(.+?) you paid extra\.$'),
  ('Balance to pay', 'Reste à payer', 'مبلغ متبقٍ للدفع', null),
  ('Already paid D{}, balance D{} – pay the rider at drop-off.', 'Déjà payé D{}, reste D{} – payez le livreur à la livraison.', 'المدفوع D{}، المتبقي D{} – ادفع للسائق عند التسليم.', '^Already paid D(.+?), balance D(.+?) – pay the rider at drop-off\.$'),
  ('Already paid D{}, balance D{} – tap to pay.', 'Déjà payé D{}, reste D{} – touchez pour payer.', 'المدفوع D{}، المتبقي D{} – اضغط للدفع.', '^Already paid D(.+?), balance D(.+?) – tap to pay\.$'),
  ('Pickup address corrected', 'Adresse de collecte corrigée', 'تم تصحيح عنوان الاستلام', null),
  ('Drop-Off address corrected', 'Adresse de livraison corrigée', 'تم تصحيح عنوان التسليم', null),
  ('Pickup address changed – approve the new price', 'Adresse de collecte modifiée – acceptez le nouveau prix', 'تغيّر عنوان الاستلام – وافق على السعر الجديد', null),
  ('Drop-Off address changed – approve the new price', 'Adresse de livraison modifiée – acceptez le nouveau prix', 'تغيّر عنوان التسليم – وافق على السعر الجديد', null),
  ('The booked pickup address was not correct.', 'L''adresse de collecte réservée n''était pas correcte.', 'عنوان الاستلام المحجوز لم يكن صحيحًا.', null),
  ('The booked drop-off address was not correct.', 'L''adresse de livraison réservée n''était pas correcte.', 'عنوان التسليم المحجوز لم يكن صحيحًا.', null),
  ('New price approved', 'Nouveau prix accepté', 'تمت الموافقة على السعر الجديد', null),
  ('Go to the corrected pickup.', 'Allez au lieu de collecte corrigé.', 'اذهب إلى مكان الاستلام المصحح.', null),
  ('Go to the corrected drop-off.', 'Allez au lieu de livraison corrigé.', 'اذهب إلى مكان التسليم المصحح.', null),
  ('New price D{} – collect the balance D{} in cash.', 'Nouveau prix D{} – encaissez le reste D{} en espèces.', 'السعر الجديد D{} – حصّل المتبقي D{} نقدًا.', '^New price D(.+?) – collect the balance D(.+?) in cash\.$'),
  ('New price D{} – collect it in cash.', 'Nouveau prix D{} – encaissez-le en espèces.', 'السعر الجديد D{} – حصّله نقدًا.', '^New price D(.+?) – collect it in cash\.$'),
  ('New price declined', 'Nouveau prix refusé', 'رُفض السعر الجديد', null),
  ('Use the booked pickup at the booked price D{}.', 'Allez au lieu de collecte réservé, au prix réservé D{}.', 'استخدم مكان الاستلام المحجوز بسعر الحجز D{}.', '^Use the booked pickup at the booked price D(.+?)\.$'),
  ('Use the booked drop-off at the booked price D{}.', 'Allez au lieu de livraison réservé, au prix réservé D{}.', 'استخدم مكان التسليم المحجوز بسعر الحجز D{}.', '^Use the booked drop-off at the booked price D(.+?)\.$'),
  ('What should we do with the parcel?', 'Que devons-nous faire du colis ?', 'ماذا نفعل بالطرد؟', null),
  ('Tap to choose: return it for free, or try again for an extra charge.', 'Choisissez : le rendre gratuitement, ou réessayer avec un supplément.', 'اضغط للاختيار: إعادته مجانًا، أو المحاولة مرة أخرى برسوم إضافية.', null),
  ('Without an answer in 5 minutes it goes back to you.', 'Sans réponse dans les 5 minutes, il revient vers vous.', 'بدون رد خلال 5 دقائق يعود إليك.', null),
  ('Without an answer in 5 minutes it goes back to {}.', 'Sans réponse dans les 5 minutes, il retourne vers {}.', 'بدون رد خلال 5 دقائق يعود إلى {}.', '^Without an answer in 5 minutes it goes back to (.+?)\.$'),
  ('The parcel is on its way back', 'Le colis est sur le retour', 'الطرد في طريق العودة', null),
  ('There was no answer, so the parcel for {} is on its way back to you.', 'Sans réponse, le colis pour {} revient vers vous.', 'لم يصل رد، لذلك الطرد المرسل إلى {} في طريق العودة إليك.', '^There was no answer, so the parcel for (.+?) is on its way back to you\.$'),
  ('There was no answer, so the parcel for {} is on its way back to {}.', 'Sans réponse, le colis pour {} retourne vers {}.', 'لم يصل رد، لذلك الطرد المرسل إلى {} في طريق العودة إلى {}.', '^There was no answer, so the parcel for (.+?) is on its way back to (.+?)\.$'),
  ('Take the parcel back', 'Rapportez le colis', 'أعد الطرد', null),
  ('Do you have your parcel back?', 'Avez-vous récupéré votre colis ?', 'هل عاد إليك طردك؟', null),
  ('Is the parcel back?', 'Le colis est-il revenu ?', 'هل عاد الطرد؟', null),
  ('The rider says the parcel for {} is back with you.', 'Le livreur dit que vous avez récupéré le colis pour {}.', 'يقول السائق إن الطرد المرسل إلى {} عاد إليك.', '^The rider says the parcel for (.+?) is back with you\.$'),
  ('The rider says the parcel for {} is back with {}.', 'Le livreur dit que le colis pour {} est revenu à {}.', 'يقول السائق إن الطرد المرسل إلى {} عاد إلى {}.', '^The rider says the parcel for (.+?) is back with (.+?)\.$'),
  ('Your booking is waiting for payment', 'Votre réservation attend le paiement', 'حجزك في انتظار الدفع', null),
  ('Pay D{} so that we can find your rider.', 'Payez D{} pour que nous trouvions votre livreur.', 'ادفع D{} لنجد لك سائقًا.', '^Pay D(.+?) so that we can find your rider\.$'),
  ('Without payment within 45 minutes the booking is cancelled.', 'Sans paiement dans les 45 minutes, la réservation est annulée.', 'يُلغى الحجز إذا لم يُدفع خلال 45 دقيقة.', null),
  ('Without payment before the pickup time the booking is cancelled.', 'Sans paiement avant l''heure de collecte, la réservation est annulée.', 'يُلغى الحجز إذا لم يُدفع قبل موعد الاستلام.', null),
  ('You have your parcel for {} back.', 'Vous avez récupéré votre colis pour {}.', 'عاد إليك الطرد المرسل إلى {}.', '^You have your parcel for (.+?) back\.$'),
  ('The parcel for {} is back with {}.', 'Le colis pour {} est revenu à {}.', 'عاد الطرد المرسل إلى {} إلى {}.', '^The parcel for (.+?) is back with (.+?)\.$'),
  ('{} goes on to the next drop-off.', '{} continue vers la livraison suivante.', 'يتابع {} إلى مكان التسليم التالي.', '^(.+?) goes on to the next drop-off\.$'),
  ('After the last one you choose: return this parcel or try again.', 'Après la dernière, vous choisissez : rendre ce colis ou réessayer.', 'بعد آخر مكان تختار: إعادة هذا الطرد أو المحاولة مرة أخرى.', null),
  ('The parcel is going back to you for free.', 'Le colis revient vers vous gratuitement.', 'الطرد يعود إليك مجانًا.', null),
  ('The parcel is going back to {} for free.', 'Le colis retourne vers {} gratuitement.', 'الطرد يعود إلى {} مجانًا.', '^The parcel is going back to (.+?) for free\.$'),
  ('The parcel is going back to you.', 'Le colis revient vers vous.', 'الطرد يعود إليك.', null),
  ('Tap to try again instead.', 'Touchez pour réessayer plutôt.', 'اضغط للمحاولة مرة أخرى بدلًا من ذلك.', null),
  ('You can book again at any time.', 'Vous pouvez réserver à nouveau à tout moment.', 'يمكنك الحجز مرة أخرى في أي وقت.', null),
  ('SmileYobu cancelled the drop-off to {}.', 'SmileYobu a annulé la livraison à {}.', 'ألغى SmileYobu التسليم إلى {}.', '^SmileYobu cancelled the drop-off to (.+?)\.$'),
  ('Thank you!', 'Merci !', 'شكرًا لك!', null),
  ('Your booking was cancelled because it was not paid.', 'Votre réservation a été annulée car elle n''a pas été payée.', 'أُلغي حجزك لأنه لم يُدفع.', null),
  ('Delivery not found', 'Livraison introuvable', 'لم يُعثر على التوصيل', null),
  ('Choose when you will pay', 'Choisissez quand payer', 'اختر وقت الدفع', null),
  ('Choose Pay at pickup or Pay at drop-off', 'Choisissez Payer à la collecte ou Payer à la livraison', 'اختر الدفع عند الاستلام أو الدفع عند التسليم', null),
  ('Please try again', 'Veuillez réessayer', 'يرجى المحاولة مرة أخرى', null),
  ('Finish the other drop-offs first, then take this parcel back to the sender', 'Terminez d''abord les autres livraisons, puis rapportez ce colis à l''expéditeur', 'أكمل أماكن التسليم الأخرى أولًا، ثم أعد هذا الطرد إلى المرسل', null),
  ('Pay now, then the rider goes there', 'Payez maintenant, puis le livreur y va', 'ادفع الآن، ثم يذهب السائق إلى هناك', null),
  ('New price D{} sent to the customer.', 'Nouveau prix D{} envoyé au client.', 'أُرسل السعر الجديد D{} إلى العميل.', '^New price D(.+?) sent to the customer\.$'),
  ('This is not possible now', 'Ce n''est pas possible maintenant', 'هذا غير ممكن الآن', null),
  ('Choose how the extra charge is paid', 'Choisissez comment payer le supplément', 'اختر كيف يُدفع المبلغ الإضافي', null),
  ('The sender asked for another pickup place', 'L''expéditeur a demandé un autre lieu de collecte', 'طلب المرسل مكان استلام آخر', null),
  ('Wait for their answer before going there.', 'Attendez sa réponse avant d''y aller.', 'انتظر رده قبل الذهاب إلى هناك.', null),
  ('Mobile Money', 'Mobile Money', 'المحفظة الإلكترونية', null),
  ('Rider', 'Livreur', 'سائق', null),
  ('The rider delivers to the booked place at the booked price.', 'Le livreur livre à l''adresse réservée, au prix réservé.', 'يوصّل السائق إلى المكان المحجوز بسعر الحجز.', null),
  ('Customer', 'Client', 'عميل', null),
  ('the recipient', 'le destinataire', 'المستلم', null),
  ('Your D{} goes back to the account you paid from.', 'Vos D{} retournent sur le compte utilisé pour payer.', 'يعود مبلغك D{} إلى الحساب الذي دفعت منه.', '^Your D(.+?) goes back to the account you paid from\.$'),
  ('Thank you.', 'Merci.', 'شكرًا.', null),
  ('your rider', 'votre livreur', 'السائق', null),
  ('This delivery is not active', 'Cette livraison n''est pas active', 'هذا التوصيل غير نشط', null),
  ('D{} paid.', 'D{} payés.', 'تم دفع D{}.', '^D(.+?) paid\.$'),
  ('Pay at drop-off', 'Payer à la livraison', 'الدفع عند التسليم', null),
  ('Please look at it again', 'Regardez-le à nouveau', 'يرجى مراجعته مرة أخرى', null),
  ('Tap to approve or decline.', 'Touchez pour accepter ou refuser.', 'اضغط للموافقة أو الرفض.', null),
  ('{} was cancelled.', '{} a été annulée.', 'تم إلغاء {}.', '^(.+?) was cancelled\.$'),
  ('The sender wants the parcel for {} back.', 'L''expéditeur veut récupérer le colis pour {}.', 'يريد المرسل استرجاع الطرد الخاص بـ {}.', '^The sender wants the parcel for (.+?) back\.$'),
  ('You are free for the next delivery.', 'Vous êtes libre pour la prochaine livraison.', 'أنت متاح للتوصيل التالي.', null),
  ('Tap to rate.', 'Touchez pour noter.', 'اضغط للتقييم.', null),
  ('The parcel has already been collected.', 'Le colis a déjà été récupéré.', 'تم استلام الطرد بالفعل.', null),
  ('Refund on its way', 'Remboursement en cours', 'المبلغ في طريق العودة إليك', null),
  ('Go to {} again and collect D{} cash before handing over.', 'Retournez chez {} et encaissez D{} avant la remise.', 'اذهب إلى {} مرة أخرى وحصّل D{} نقدًا قبل التسليم.', '^Go to (.+?) again and collect D(.+?) cash before handing over\.$'),
  ('Not paid in time', 'Pas payé à temps', 'لم يُدفع في الوقت المحدد', null),
  ('Choose Pay now or Pay at drop-off', 'Choisissez Payer maintenant ou Payer à la livraison', 'اختر الدفع الآن أو الدفع عند التسليم', null),
  ('The distance could not be confirmed.', 'La distance n''a pas pu être confirmée.', 'تعذّر تأكيد المسافة.', null),
  ('Arrived (test mode: location not checked).', 'Arrivé (mode test : position non vérifiée).', 'تم الوصول (وضع التجربة: لم يُتحقق من الموقع).', null),
  ('This delivery is already paid, so the payment cannot be changed', 'Cette livraison est déjà payée, le paiement ne peut donc pas être modifié', 'هذا التوصيل مدفوع بالفعل، لذلك لا يمكن تغيير الدفع', null),
  ('With several drop-offs the sender pays the whole trip: online now, or in cash at the pickup', 'Avec plusieurs livraisons, l''expéditeur paie toute la course : en ligne maintenant, ou en espèces à la collecte', 'مع عدة أماكن تسليم يدفع المرسل الرحلة كاملة: عبر الإنترنت الآن، أو نقدًا عند الاستلام', null),
  ('The parcel is going back to {}', 'Le colis retourne vers {}', 'الطرد يعود إلى {}', '^The parcel is going back to (.+?)$'),
  ('Open Profile to see them.', 'Ouvrez Profil pour les voir.', 'افتح «الملف الشخصي» لرؤيتها.', null),
  ('New price D{}.', 'Nouveau prix D{}.', 'السعر الجديد D{}.', '^New price D(.+?)\.$'),
  ('Finish drop-off {} first', 'Terminez d''abord la livraison {}', 'أكمل التسليم {} أولًا', '^Finish drop-off (.+?) first$'),
  ('Delivery cancelled', 'Livraison annulée', 'أُلغي التوصيل', null),
  ('Open Profile for details.', 'Ouvrez Profil pour les détails.', 'افتح «الملف الشخصي» للتفاصيل.', null),
  ('There is only one second try.', 'Un seul deuxième essai est possible.', 'توجد محاولة ثانية واحدة فقط.', null),
  ('The recipient', 'Le destinataire', 'المستلم', null),
  ('Please take the photo of the parcel back with the sender', 'Prenez la photo du colis rendu à l''expéditeur', 'يرجى التقاط صورة الطرد بعد إعادته إلى المرسل', null),
  ('How was your delivery with {}?', 'Comment s''est passée votre livraison avec {} ?', 'كيف كان التوصيل مع {}؟', '^How was your delivery with (.+?)\?$'),
  ('Pay now', 'Payer maintenant', 'ادفع الآن', null),
  ('The price stays D{}.', 'Le prix reste D{}.', 'يبقى السعر D{}.', '^The price stays D(.+?)\.$'),
  ('The parcel is already back with {}.', 'Le colis est déjà revenu à {}.', 'عاد الطرد بالفعل إلى {}.', '^The parcel is already back with (.+?)\.$'),
  ('Pay at pickup', 'Payer à la collecte', 'الدفع عند الاستلام من المرسل', null),
  ('Nothing has changed', 'Rien n''a changé', 'لم يتغير شيء', null),
  ('The return has not been started', 'Le retour n''a pas commencé', 'لم تبدأ الإعادة', null),
  ('The sender did not answer.', 'L''expéditeur n''a pas répondu.', 'لم يرد المرسل.', null),
  ('Choose Cash, Mobile Money or Bank Card', 'Choisissez espèces, mobile money ou carte bancaire', 'اختر نقدًا أو المحفظة الإلكترونية أو البطاقة البنكية', null),
  ('With several drop-offs a place can only be corrected within 1 km.', 'Avec plusieurs livraisons, un lieu ne peut être corrigé que dans un rayon de 1 km.', 'مع عدة أماكن تسليم يمكن تصحيح المكان ضمن 1 كم فقط.', null),
  ('This delivery is already finished', 'Cette livraison est déjà terminée', 'انتهى هذا التوصيل بالفعل', null),
  ('you', 'vous', 'إليك', null),
  ('This is not your delivery', 'Ce n''est pas votre livraison', 'هذا ليس توصيلك', null),
  ('Still waiting for the customer to answer the last change', 'En attente de la réponse du client au dernier changement', 'لا نزال ننتظر رد العميل على التغيير الأخير', null),
  ('The recipient asked for another place', 'Le destinataire a demandé un autre endroit', 'طلب المستلم مكانًا آخر', null),
  ('The rider waited 10 minutes at the pickup and had to leave.', 'Le livreur a attendu 10 minutes à la collecte et a dû partir.', 'انتظر السائق 10 دقائق في مكان الاستلام ثم اضطر إلى المغادرة.', null),
  ('Use the booked place, or ask Dispatch to book the new place separately', 'Utilisez le lieu réservé, ou demandez à l''équipe SmileYobu de réserver le nouveau lieu séparément', 'استخدم المكان المحجوز، أو اطلب من فريق SmileYobu حجز المكان الجديد بشكل منفصل', null),
  ('Bank Card', 'Carte bancaire', 'بطاقة بنكية', null),
  ('The 10-minute waiting time has started.', 'Les 10 minutes d''attente ont commencé.', 'بدأ وقت الانتظار وهو 10 دقائق.', null),
  ('You can leave after {}', 'Vous pouvez partir après {}', 'يمكنك المغادرة بعد {}', '^You can leave after (.+?)$'),
  ('To send it again, please book a new delivery', 'Pour le renvoyer, faites une nouvelle réservation', 'لإرساله مرة أخرى، يرجى حجز توصيل جديد', null),
  ('New delivery offer', 'Nouvelle offre de livraison', 'عرض توصيل جديد', null),
  ('Cash is paid to the rider.', 'Les espèces sont données au livreur.', 'تُدفع النقود للسائق.', null),
  ('Waiting for you until {} (10 minutes, free).', 'Je vous attends jusqu''à {} (10 minutes, gratuit).', 'في انتظارك حتى {} (10 دقائق مجانًا).', '^Waiting for you until (.+?) \(10 minutes, free\)\.$'),
  ('The second try was no longer possible.', 'Le deuxième essai n''était plus possible.', 'لم تعد المحاولة الثانية ممكنة.', null),
  ('Cash', 'Espèces', 'نقدًا', null),
  ('The parcel is going back to {}, free of charge', 'Le colis retourne vers {}, gratuitement', 'الطرد يعود إلى {} مجانًا', '^The parcel is going back to (.+?), free of charge$'),
  ('New price D{} instead of D{}.', 'Nouveau prix D{} au lieu de D{}.', 'السعر الجديد D{} بدلًا من D{}.', '^New price D(.+?) instead of D(.+?)\.$'),
  ('The price has changed.', 'Le prix a changé.', 'تغيّر السعر.', null),
  ('Your rider', 'Votre livreur', 'السائق', null),
  ('The address changed.', 'L''adresse a changé.', 'تغيّر العنوان.', null),
  ('You can book again.', 'Vous pouvez réserver à nouveau.', 'يمكنك الحجز مرة أخرى.', null),
  ('Already answered', 'Déjà répondu', 'تم الرد بالفعل', null),
  ('Hand over the parcel.', 'Remettez le colis.', 'سلّم الطرد.', null),
  ('Recorded as a no-show.', 'Noté comme absence.', 'سُجّل كعدم حضور.', null),
  ('The place was corrected.', 'Le lieu a été corrigé.', 'تم تصحيح المكان.', null),
  ('No charge.', 'Sans frais.', 'بدون رسوم.', null),
  ('The sender paid.', 'L''expéditeur a payé.', 'دفع المرسل.', null),
  ('Tap "Arrived" at the pickup first', 'Touchez d''abord « Je suis arrivé » à la collecte', 'اضغط أولًا «وصلت» في مكان الاستلام', null),
  ('Your payment is being refunded to the account you paid from.', 'Votre paiement est remboursé sur le compte utilisé pour payer.', 'يُعاد المبلغ إلى الحساب الذي دفعت منه.', null),
  ('SmileYobu Dispatch cancelled', 'L''équipe SmileYobu a annulé', 'ألغى فريق SmileYobu', null),
  ('The price went down to D{}.', 'Le prix a baissé à D{}.', 'انخفض السعر إلى D{}.', '^The price went down to D(.+?)\.$'),
  ('D{} goes back to the account you paid from.', 'D{} retournent sur le compte utilisé pour payer.', 'يعود D{} إلى الحساب الذي دفعت منه.', '^D(.+?) goes back to the account you paid from\.$'),
  ('Arrived.', 'Arrivé.', 'تم الوصول.', null),
  ('The rider tries to deliver to {} again.', 'Le livreur réessaie de livrer à {}.', 'يحاول السائق التوصيل إلى {} مرة أخرى.', '^The rider tries to deliver to (.+?) again\.$'),
  ('Sender did not come within 10 minutes', 'L''expéditeur n''est pas venu dans les 10 minutes', 'لم يأتِ المرسل خلال 10 دقائق', null),
  ('The price stays the same.', 'Le prix reste le même.', 'يبقى السعر كما هو.', null),
  ('Turn on location and try again', 'Activez la localisation et réessayez', 'شغّل الموقع وحاول مرة أخرى', null),
  ('"Arrived" works within 150 m.', '« Arrivé » fonctionne à moins de 150 m.', 'يعمل زر «وصلت» ضمن 150 مترًا.', null),
  ('Pay at delivery', 'Payer à la livraison', 'الدفع عند التسليم', null),
  ('Please confirm.', 'Veuillez confirmer.', 'يرجى التأكيد.', null),
  ('Not paid within 1 hour', 'Pas payé dans l''heure', 'لم يُدفع خلال ساعة', null),
  ('Declined.', 'Refusé.', 'تم الرفض.', null),
  ('Handing over to the recipient now.', 'Remise au destinataire en cours.', 'جارٍ التسليم إلى المستلم الآن.', null),
  ('Returning it is free.', 'Le retour est gratuit.', 'الإعادة مجانية.', null),
  ('New price D{} approved.', 'Nouveau prix D{} accepté.', 'تمت الموافقة على السعر الجديد D{}.', '^New price D(.+?) approved\.$'),
  ('Not paid before the pickup time', 'Pas payé avant l''heure de collecte', 'لم يُدفع قبل موعد الاستلام', null),
  ('Then you can choose', 'Ensuite, vous pourrez choisir', 'بعدها يمكنك الاختيار', null),
  ('Your parcel is coming back', 'Votre colis revient vers vous', 'طردك في طريق العودة إليك', null),
  ('{} could not be reached.', '{} n''a pas pu être joint.', 'تعذّر الوصول إلى {}.', '^(.+?) could not be reached\.$'),
  ('You have already chosen to try again', 'Vous avez déjà choisi de réessayer', 'لقد اخترت المحاولة مرة أخرى بالفعل', null),
  ('The extra D{} goes back to the account you paid from.', 'Les D{} en trop retournent sur le compte utilisé pour payer.', 'يعود المبلغ الزائد D{} إلى الحساب الذي دفعت منه.', '^The extra D(.+?) goes back to the account you paid from\.$'),
  ('Take the parcel for {} back to the sender.', 'Rapportez le colis pour {} à l''expéditeur.', 'أعد الطرد الخاص بـ {} إلى المرسل.', '^Take the parcel for (.+?) back to the sender\.$'),
  ('You are about {} m from the {}.', 'Vous êtes à environ {} m ({}).', 'أنت على بعد حوالي {} م ({}).', '^You are about (.+?) m from the (.+?)\.$'),
  ('The customer cancelled', 'Le client a annulé', 'ألغى العميل', null),
  ('The sender is asked to confirm.', 'L''expéditeur doit confirmer.', 'يُطلب من المرسل التأكيد.', null),
  ('The rider first finishes the other drop-offs.', 'Le livreur termine d''abord les autres livraisons.', 'يكمل السائق أماكن التسليم الأخرى أولًا.', null),
  ('Please go to {} again.', 'Retournez chez {}.', 'يرجى الذهاب إلى {} مرة أخرى.', '^Please go to (.+?) again\.$'),
  ('The rider tries again.', 'Le livreur réessaie.', 'يحاول السائق مرة أخرى.', null),
  ('Please sign in', 'Veuillez vous connecter', 'يرجى تسجيل الدخول', null),
  ('Your location is not available.', 'Votre position n''est pas disponible.', 'موقعك غير متاح.', null),
  ('SmileYobu Dispatch', 'Équipe SmileYobu', 'فريق SmileYobu', null),
  ('Call the recipient and the sender.', 'Appelez le destinataire et l''expéditeur.', 'اتصل بالمستلم والمرسل.', null),
  ('This booking was already cancelled.', 'Cette réservation était déjà annulée.', 'كان هذا الحجز ملغى بالفعل.', null),
  ('Nobody there?', 'Il n''y a personne ?', 'لا يوجد أحد؟', null),
  ('Only before the parcel is collected', 'Seulement avant la collecte du colis', 'فقط قبل استلام الطرد', null),
  ('{} pays D{} cash before getting the parcel.', '{} paie D{} en espèces avant de recevoir le colis.', 'يدفع {} مبلغ D{} نقدًا قبل استلام الطرد.', '^(.+?) pays D(.+?) cash before getting the parcel\.$'),
  ('On my way', 'J''arrive', 'أنا في الطريق', null),
  ('Coming in 5 minutes', 'J''arrive dans 5 minutes', 'سأصل خلال 5 دقائق', null),
  ('Please call me', 'Appelez-moi s''il vous plaît', 'يرجى الاتصال بي', null),
  ('the sender', 'l''expéditeur', 'المرسل', null),
  ('{} drop-offs', '{} livraisons', '{} أماكن تسليم', '^(.+?) drop-offs$'),
  ('{} is on the way to {}.', '{} est en route vers {}.', '{} في الطريق إلى {}.', '^(.+?) is on the way to (.+?)\.$'),
  ('{} is on the way to the pickup.', '{} est en route vers le lieu de collecte.', '{} في الطريق إلى مكان الاستلام.', '^(.+?) is on the way to the pickup\.$'),
  ('{} has collected the parcel.', '{} a récupéré le colis.', 'استلم {} الطرد.', '^(.+?) has collected the parcel\.$'),
  ('{} has collected the parcels.', '{} a récupéré les colis.', 'استلم {} الطرود.', '^(.+?) has collected the parcels\.$'),
  ('{} accepted your delivery.', '{} a accepté votre livraison.', 'قبل {} طلب التوصيل.', '^(.+?) accepted your delivery\.$'),
  ('Delivered to {}.', 'Livré à {}.', 'تم التوصيل إلى {}.', '^Delivered to (.+?)\.$'),
  ('SmileYobu cancelled your delivery.', 'SmileYobu a annulé votre livraison.', 'ألغى SmileYobu طلب التوصيل.', null)
on conflict (en) do nothing;   -- corrections made in the table stay

-- One sentence; unknown sentences stay in English.
create or replace function public.spectrum_say_sentence(p_text text, p_lang text)
returns text language plpgsql stable set search_path = '' as $$
declare
  t public.spectrum_texts;
  v_try text;
  v_to text;
  v_found text[];
  v_parts text[];
  v_value text;
  v_own text;
  v_out text;
begin
  -- As it is; with a full stop; without a full stop.
  foreach v_try in array array[p_text, p_text || '.', regexp_replace(p_text, '\.$', '')] loop
    select * into t from public.spectrum_texts x where x.en = v_try;
    if found then
      v_out := case p_lang when 'fr' then t.fr else t.ar end;
      exit;
    end if;
    for t in select * from public.spectrum_texts x where x.pattern is not null order by length(x.en) desc loop
      v_found := regexp_match(v_try, t.pattern);
      if v_found is null then continue; end if;
      v_parts := string_to_array(case p_lang when 'fr' then t.fr else t.ar end, '{}');
      v_out := v_parts[1];
      for i in 2 .. array_length(v_parts, 1) loop
        v_value := coalesce(v_found[i - 1], '');
        select case p_lang when 'fr' then x.fr else x.ar end into v_own from public.spectrum_texts x where x.en = btrim(v_value) and x.pattern is null;
        -- Names and numbers keep their own direction inside an Arabic sentence.
        v_out := v_out || coalesce(v_own, case p_lang when 'ar' then chr(8296) || v_value || chr(8297) else v_value end) || v_parts[i];
      end loop;
      exit;
    end loop;
    exit when v_out is not null;
  end loop;
  if v_out is null then return p_text; end if;
  if v_try <> p_text then
    v_out := case when p_text like '%.' then v_out || '.' else regexp_replace(v_out, '\.$', '') end;
  end if;
  return v_out;
end;
$$;

create or replace function public.spectrum_say(p_text text, p_lang text)
returns text language sql stable set search_path = '' as $$
  select string_agg((select string_agg(public.spectrum_say_sentence(btrim(s.sentence), p_lang), ' ' order by s.n)
                       from regexp_split_to_table(p.part, '(?<=[.!?])\s+(?=[^a-z\s])') with ordinality s(sentence, n)), ' · ' order by p.n)
    from unnest(string_to_array(p_text, ' · ')) with ordinality p(part, n);
$$;
revoke all on function public.spectrum_say_sentence(text, text) from public, anon, authenticated;
revoke all on function public.spectrum_say(text, text) from public, anon, authenticated;

create or replace function public.spectrum_push(p_user uuid, p_title text, p_body text, p_data jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_secret text;
  d public.deliveries;
  v_label text;
  v_lang text;
begin
  if p_user is null then return; end if;
  if not exists (select 1 from public.push_tokens where user_id = p_user) then return; end if;
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'smileyobu_push_secret';
  if v_secret is null then return; end if;

  -- Put the name and place next to the delivery code.
  begin
    if coalesce(p_data->>'delivery_id', '') <> '' then
      select * into d from public.deliveries where id = (p_data->>'delivery_id')::uuid;
      if found and coalesce(d.reference, '') <> '' then
        if p_user = d.customer_id then
          v_label := concat_ws(' ', nullif(btrim(d.recipient_name), ''),
                       '(' || public.spectrum_area(d.destination_label) || ')') || ' · ' || d.reference;
        elsif exists (select 1 from public.delivery_offers o where o.delivery_id = d.id and o.rider_id = p_user) then
          v_label := concat_ws(' ', nullif(btrim(d.sender_name), ''),
                       '(' || concat_ws(' → ', public.spectrum_area(d.pickup_label), public.spectrum_area(d.destination_label)) || ')')
                     || ' · ' || d.reference;
        else
          v_label := d.reference || ' · ' || concat_ws(' ', nullif(btrim(d.sender_name), ''),
                       '(' || concat_ws(' → ', public.spectrum_area(d.pickup_label), public.spectrum_area(d.destination_label)) || ')');
        end if;
        v_label := btrim(replace(v_label, '()', ''));
        if position(d.reference in coalesce(p_title, '')) > 0 then
          p_title := replace(p_title, d.reference, v_label);
        elsif position(d.reference in coalesce(p_body, '')) > 0 then
          p_body := replace(p_body, d.reference, v_label);
        end if;
      end if;
    end if;
  exception when others then null; -- a label problem must never stop the notification
  end;

  -- In the language this person has chosen in the app. Chat messages stay as they were typed.
  begin
    select l.language into v_lang from public.app_languages l where l.user_id = p_user;
    if v_lang in ('fr', 'ar') then
      p_title := public.spectrum_say(p_title, v_lang);
      if p_data->>'kind' is distinct from 'chat' then
        p_body := public.spectrum_say(p_body, v_lang);
      elsif btrim(p_body) in ('On my way', 'Coming in 5 minutes', 'Please call me') then
        p_body := public.spectrum_say(p_body, v_lang);
      end if;
    end if;
  exception when others then null; -- better in English than not at all
  end;

  -- In the language this person has chosen in the app. Chat messages stay as they were typed.
  begin
    select l.language into v_lang from public.app_languages l where l.user_id = p_user;
    if v_lang in ('fr', 'ar') then
      p_title := public.spectrum_say(p_title, v_lang);
      if p_data->>'kind' is distinct from 'chat' then
        p_body := public.spectrum_say(p_body, v_lang);
      elsif btrim(p_body) in ('On my way', 'Coming in 5 minutes', 'Please call me') then
        p_body := public.spectrum_say(p_body, v_lang);
      end if;
    end if;
  exception when others then null; -- better in English than not at all
  end;

  perform net.http_post(
    url := 'https://bvktrpyefynrjqrabxas.supabase.co/functions/v1/push',
    body := jsonb_build_object('user_id', p_user, 'title', p_title, 'body', p_body, 'data', coalesce(p_data, '{}'::jsonb)),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret));
exception when others then
  null;
end;
$$;

commit;

select 'SQL 054 notifications' as "check", case when to_regprocedure('public.set_my_language(text)') is not null
  and pg_get_functiondef('public.spectrum_push(uuid, text, text, jsonb)'::regprocedure) like '%spectrum_say%'
  and public.spectrum_say('Ida (Fajara) · SY-123456 · Hamza is nearby with the parcel. Please let the recipient know.', 'fr')
      = 'Ida (Fajara) · SY-123456 · Hamza est tout près avec le colis. Prévenez le destinataire.' then 'OK' else 'PROBLEM' end as result;
