-- SmileYobu · CHECK ONLY (changes nothing).
-- Finds the database rule that says "final fee verification and payment settlement
-- required before handover", and the triggers on the deliveries table.
-- Run it, click the "definition" cell of each row, copy the text and paste it into the chat.

select 'function' as kind, p.proname as name, pg_get_functiondef(p.oid) as definition
  from pg_proc p
  join pg_namespace ns on ns.oid = p.pronamespace
 where ns.nspname = 'public'
   and p.prokind = 'f'
   and p.prosrc ilike '%verification%'
union all
select 'trigger', t.tgname || ' on ' || c.relname, pg_get_triggerdef(t.oid)
  from pg_trigger t
  join pg_class c on c.oid = t.tgrelid
  join pg_namespace ns on ns.oid = c.relnamespace
 where ns.nspname = 'public' and not t.tgisinternal
   and c.relname in ('deliveries', 'delivery_offers', 'delivery_events');
