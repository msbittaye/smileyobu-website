-- SmileYobu SQL 78 (1 Jan 2027). Needs SQL 77. Safe to run again.
-- The word "package" instead of "parcel" in all messages (owner, 1 Jan 2027). Only words: no rule changes.
-- When an older SQL file is run again later, run this one after it.
begin;
do $$
declare r record; f text; g text;
begin
  for r in select p.oid, p.proname from pg_proc p join pg_language l on l.oid = p.prolang
            where p.pronamespace = 'public'::regnamespace and p.prokind = 'f' and l.lanname in ('sql', 'plpgsql')
              and p.proname <> 'spectrum_quiet_support' and p.prosrc ~ '\m[Pp]arcels?\M' loop
    f := pg_get_functiondef(r.oid);
    -- 'parcel' alone is the name of a field that the app reads: it stays.
    g := replace(f, '''parcel''', '''~field~''');
    g := regexp_replace(g, '\mparcel(s?)\M', 'package\1', 'g');
    g := regexp_replace(g, '\mParcel(s?)\M', 'Package\1', 'g');
    g := replace(g, '''~field~''', '''parcel''');
    if g <> f then execute g; end if;
  end loop;
end $$;

-- Ready messages of the support chat: with the old and with the new word.
do $$
declare f text := replace(pg_get_functiondef('public.spectrum_quiet_support(uuid)'::regprocedure), chr(13), '');
  a text := '''My parcel is late'', ''My parcel is lost or damaged'',';
begin
  if position('My package is late' in f) > 0 then return; end if;
  if position(a in f) = 0 then raise exception 'SQL 78: part not found in spectrum_quiet_support'; end if;
  execute replace(f, a, a || ' ''My package is late'', ''My package is lost or damaged'',');
end $$;

-- French and Arabic stay the same; only the English side gets the new word (the old one stays for older messages).
insert into public.spectrum_texts (en, fr, ar, pattern)
  select regexp_replace(en, '\mparcel(s?)\M', 'package\1', 'g'), fr, ar, regexp_replace(pattern, '\mparcel(s?)\M', 'package\1', 'g')
    from public.spectrum_texts where en ~ '\mparcels?\M'
  on conflict (en) do update set fr = excluded.fr, ar = excluded.ar, pattern = excluded.pattern;
commit;
notify pgrst, 'reload schema';

-- Check: expect 3 x OK.
select 'Messages say package' as "check", case when not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace
    and p.proname <> 'spectrum_quiet_support' and replace(p.prosrc, '''parcel''', '') ~ '\m[Pp]arcels?\M') then 'OK' else 'PROBLEM' end as result
union all select 'The app still finds its fields', case when (select count(*) from pg_proc where pronamespace = 'public'::regnamespace
    and proname in ('my_delivery_status', 'spectrum_booking_json', 'spectrum_rider_delivery_json') and prosrc like '%''parcel'', public.spectrum_stop_json%') = 3 then 'OK' else 'PROBLEM' end
union all select 'French and Arabic', case when (select count(*) from public.spectrum_texts where en ~ '\mpackages?\M') >= 30 then 'OK' else 'PROBLEM' end;
