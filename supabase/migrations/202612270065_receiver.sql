-- SmileYobu · SQL 065 (27 Dec 2026)
--  1. "receiver" instead of "recipient" in all messages of the server. Only the words people read are
--     changed. Names of columns and the answers the app sends stay as they are.
--  2. Every notification stays on the phone with its own time, until the person swipes it away or opens
--     it (SQL 064 let a new one take the place of the one before).
-- Safe to run again.
begin;

do $$
declare f record; v text;
begin
  for f in select p.oid from pg_proc p
            where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
              and replace(p.prosrc, '''recipient''', '') ~ '\y[Rr]ecipients?\y'
  loop
    v := replace(pg_get_functiondef(f.oid), '''recipient''', '~~r~~'); -- a value, not a text
    v := regexp_replace(v, '\yrecipient(s?)\y', 'receiver\1', 'g');
    v := regexp_replace(v, '\yRecipient(s?)\y', 'Receiver\1', 'g');
    execute replace(v, '~~r~~', '''recipient''');
  end loop;
end $$;

-- French and Arabic notifications find their translation with the English text.
do $$
declare c record;
begin
  for c in select column_name from information_schema.columns
            where table_schema = 'public' and table_name = 'spectrum_texts' and data_type = 'text'
              and column_name not in ('fr', 'ar')
  loop
    execute format('update public.spectrum_texts set %1$I = regexp_replace(regexp_replace(%1$I, ''\yrecipient(s?)\y'', ''receiver\1'', ''g''),
      ''\yRecipient(s?)\y'', ''Receiver\1'', ''g'') where %1$I ~ ''\y[Rr]ecipients?\y''', c.column_name);
  end loop;
end $$;

do $$
declare v text;
begin
  v := pg_get_functiondef('public.spectrum_push(uuid,text,text,jsonb)'::regprocedure);
  v := regexp_replace(v, '  -- The progress of one delivery or trip is one notification.*(  -- Put the name and place)', '\1');
  v := replace(v, ' || jsonb_strip_nulls(jsonb_build_object(''thread'', v_thread))', '');
  v := replace(v, E'  v_thread text;\n', '');
  execute v;
end $$;

commit;

select 'SQL 065' as item,
       case when not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
                              and replace(p.prosrc, '''recipient''', '') ~ '\y[Rr]ecipients?\y')
             and not exists (select 1 from public.spectrum_texts t where to_jsonb(t)::text ~ '\y[Rr]ecipients?\y')
             and pg_get_functiondef('public.spectrum_push(uuid,text,text,jsonb)'::regprocedure) not like '%thread%'
             and pg_get_functiondef('public.spectrum_push(uuid,text,text,jsonb)'::regprocedure) like '%net.http_post%'
            then 'OK' else 'PROBLEM' end as result;
