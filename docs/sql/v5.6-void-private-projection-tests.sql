-- Staging only: private projection integration rehearsal. Does not call the live mutation API.
do $test$
declare x record; b record; a record; d record; req uuid:=gen_random_uuid(); unit_cents bigint;
begin
 select i.id as item_id,i.quantity,i.unit_price,i.line_total,s.id as sid,s.responsible_id
 into x from private.hw56_effective_department_lines dl
 join public.order_items i on i.id=dl.order_item_id
 join public.sala_table_sessions s on s.id=dl.session_id
 join public.orders o on o.id=dl.order_id
 join private.hw56_session_projection p on p.session_id=s.id
 where s.closed_at is null and o.payment_status='unpaid'
 and dl.department_status in ('received','accepted','preparing')
 and not p.projection_mismatch and i.unit_price=round(i.unit_price,2) and i.line_total=i.quantity*i.unit_price
 and not exists(select 1 from public.sala_payments sp where sp.session_id=s.id)
 and not exists(select 1 from private.hw53_checkout_reservations cr where cr.session_id=s.id and cr.state='reserved')
 and not exists(select 1 from public.sala_roman_plans rp where rp.session_id=s.id and rp.cancelled_at is null)
 order by i.unit_price desc,i.id limit 1;
 if not found then raise exception 'No eligible staging fixture';end if;
 select * into b from private.hw56_session_projection where session_id=x.sid;
 unit_cents:=round(x.unit_price*100)::bigint;
 begin
  insert into private.hw56_item_voids(request_id,session_id,order_item_id,actor_id,quantity,unit_price,reason)
  values(req,x.sid,x.item_id,x.responsible_id,x.quantity,x.unit_price,'order_error');
  select * into a from private.hw56_session_projection where session_id=x.sid;
  select * into d from private.hw56_effective_department_lines where order_item_id=x.item_id;
  if a.original_consumption_cents is distinct from b.original_consumption_cents
   or a.effective_consumption_cents is distinct from b.effective_consumption_cents-x.quantity*unit_cents
   or a.projected_total_cents is distinct from b.projected_total_cents-x.quantity*unit_cents
   or a.allocated_cents is distinct from b.allocated_cents-x.quantity*unit_cents
   or a.cover_cents is distinct from b.cover_cents or a.projection_mismatch
   or d.effective_quantity is distinct from 0::bigint or d.voided_quantity is distinct from x.quantity::bigint
   or jsonb_array_length(d.void_history)<>1 or d.void_history->0->>'request_id' is distinct from req::text
   or not exists(select 1 from public.order_items i where i.id=x.item_id and i.quantity=x.quantity and i.line_total=x.line_total)
  then raise exception 'Projection assertion failed';end if;
  raise exception using errcode='PZ001',message='Intentional fixture rollback';
 exception when sqlstate 'PZ001' then null;
 end;
 if exists(select 1 from private.hw56_item_voids where request_id=req)
 or not exists(select 1 from private.hw56_session_projection p where p.session_id=x.sid and p.projected_total_cents=b.projected_total_cents and p.void_cents=b.void_cents)
 then raise exception 'Rollback assertion failed';end if;
end $test$;
select 'full void projection and rollback passed' as result,
 (select count(*) from private.hw56_item_voids) as ledger_rows,
 (select count(*) from private.hw56_session_projection where closed_at is null and projection_mismatch) as mismatches_open,
 has_table_privilege('authenticated','private.hw56_session_projection','select') as client_read,
 has_table_privilege('anon','private.hw56_effective_department_lines','select') as anonymous_read;
-- Executed result: pass; ledger_rows=0, mismatches_open=0, both client privileges false.
-- Initial test failed due to typo hw56_checkout_reservations, corrected to hw53_checkout_reservations.
-- No open multi-quantity fixture: partial integration still needs isolated fixture.
-- This is NOT a live RPC, concurrency, notification or browser test.
