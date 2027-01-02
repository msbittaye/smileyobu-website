-- SmileYobu SQL 77 (30 Dec 2026). Needs SQL 76. Safe to run again.
-- Booked before we close, but paid after we have closed: no search in the middle of the night.
-- Riders are asked when we open, and the customer is told so. Up to 15 minutes after closing the search still starts at once.
begin;

create or replace function public.spectrum_closed_for_search()
returns boolean language sql stable security definer set search_path = '' as $$
  select not public.spectrum_is_open(now()) and not public.spectrum_is_open(now() - interval '15 minutes');
$$;
revoke all on function public.spectrum_closed_for_search() from public, anon, authenticated;

do $$
declare f text; a text; b text;
begin
  f := replace(pg_get_functiondef('public.spectrum_search_after_payment()'::regprocedure), chr(13), '');
  a := 'new.dispatch_search_from := now();';
  b := 'new.dispatch_search_from := case when new.scheduled_for is null and public.spectrum_closed_for_search() then public.spectrum_next_open(now()) else now() end;';
  if position(b in f) = 0 then
    if position(a in f) = 0 then raise exception 'SQL 77: part not found in spectrum_search_after_payment'; end if;
    execute replace(f, a, b);
  end if;

  select replace(pg_get_functiondef(p.oid), chr(13), '') into f from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.proname = 'spectrum_payment_succeeded';
  a := 'then '' We are now looking for a rider.'' else '''' end)';
  b := 'then case when public.spectrum_closed_for_search() then '' We look for a rider when we open at '' || public.spectrum_when_open(now()) || ''. You can cancel free of charge.'' else '' We are now looking for a rider.'' end else '''' end)';
  if position(b in f) = 0 then
    if position(a in f) = 0 then raise exception 'SQL 77: part not found in spectrum_payment_succeeded'; end if;
    execute replace(f, a, b);
  end if;
end $$;

insert into public.spectrum_texts (en, fr, ar, pattern) values
  ('We look for a rider when we open at {}.', 'Nous chercherons un livreur à notre ouverture, à {}.', 'سنبحث عن سائق عندما نفتح في {}.', '^We look for a rider when we open at (.+?)\.$'),
  ('You can cancel free of charge.', 'Vous pouvez annuler gratuitement.', 'يمكنك الإلغاء مجانًا.', null)
on conflict (en) do update set fr = excluded.fr, ar = excluded.ar, pattern = excluded.pattern;
commit;
notify pgrst, 'reload schema';

-- Check: expect 2 x OK.
select 'Paid while closed: search at opening time' as "check", case when pg_get_functiondef('public.spectrum_search_after_payment()'::regprocedure) like '%closed_for_search%' then 'OK' else 'PROBLEM' end as result
union all select 'The customer is told', case when (select prosrc from pg_proc where pronamespace = 'public'::regnamespace and proname = 'spectrum_payment_succeeded') like '%closed_for_search%' then 'OK' else 'PROBLEM' end;
