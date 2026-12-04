-- V5.6 phase 3: historical variant prices and private mutation, staging only.
-- No public RPC, no grants, no connection to legacy bill readers.
create function private.hw56_historical_unit(p_base numeric,p_options jsonb,p_qty integer,p_total numeric)
returns numeric language plpgsql immutable security invoker set search_path='' as $fn$
declare opt jsonb; unit_price numeric;
begin
 if p_base is null or p_base<0 or p_qty is null or p_qty<=0 or p_total is null
 or jsonb_typeof(p_options) is distinct from 'array' then
 raise exception 'Invalid historical line' using errcode='22023';end if;
 unit_price:=p_base;
 for opt in select value from jsonb_array_elements(p_options) loop
  if jsonb_typeof(opt->'price') is distinct from 'number' then
   raise exception 'Missing historical option price' using errcode='22023';end if;
  unit_price:=unit_price+(opt->>'price')::numeric;
 end loop;
 unit_price:=round(unit_price,2);
 if unit_price<0 or p_total is distinct from unit_price*p_qty then
 raise exception 'Historical price mismatch' using errcode='22023';end if;
 return unit_price;
end $fn$;
revoke all on function private.hw56_historical_unit(numeric,jsonb,integer,numeric) from public,anon,authenticated,service_role;

create or replace view private.hw56_effective_order_totals with (security_invoker=true) as
select so.session_id,o.id as order_id,o.status,round(o.total*100)::bigint as recorded_order_cents,
 coalesce(sum(round(i.line_total*100)::bigint),0)::bigint as original_cents,
 coalesce(sum(round(i.effective_line_total*100)::bigint),0)::bigint as effective_cents,
 coalesce(sum(round((i.line_total-i.effective_line_total)*100)::bigint),0)::bigint as void_cents,
 count(*) filter(where i.id is not null and (i.effective_quantity<0 or i.effective_line_total<0
 or (i.voided_quantity>0 and i.effective_line_total*i.quantity<>i.effective_quantity*i.line_total))) as invalid_effective_lines
from public.sala_session_orders so join public.orders o on o.id=so.order_id
left join private.hw56_effective_items i on i.order_id=o.id
where o.status<>'cancelled' group by so.session_id,o.id,o.status,o.total;
revoke all on private.hw56_effective_order_totals from public,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION private.hw56_validate_void(p_session uuid, p_item uuid, p_revision bigint, p_expected_remaining bigint, p_department_revision bigint, p_qty integer, p_reason text, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; o public.orders; i public.order_items;
 d private.hw53_department_progress; v_qty bigint; v_amount numeric; bill jsonb; quote jsonb; historical_unit numeric; projected private.hw56_session_projection;
begin
 if auth.uid() is null or not coalesce(public.staff_has_operation_access('waiter','view_tables'),false)
 or not coalesce(public.staff_has_operation_access('waiter','edit_order'),false)
 then raise exception 'Permission denied' using errcode='42501';end if;
 if p_session is null or p_item is null or p_revision is null or p_expected_remaining is null
 or p_department_revision is null or p_qty is null or p_qty<=0
 or p_reason is null or p_reason not in ('customer_changed_mind','order_error','unavailable','preparation_error','other')
 or char_length(coalesce(p_note,''))>500 or (p_reason='other' and nullif(btrim(p_note),'') is null)
 then raise exception 'Invalid void request' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where id=p_session for update;
 if not found or s.closed_at is not null then raise exception 'Session unavailable' using errcode='22023';end if;
 if s.revision is distinct from p_revision then raise exception 'Session changed; refresh' using errcode='40001';end if;
 perform private.hw53_assert_unfrozen(p_session);
 perform private.hw53_assert_no_roman_plan(p_session);
 if exists(select 1 from public.sala_payments where session_id=p_session)
 then raise exception 'Payment recorded: accounting adjustment required' using errcode='22023';end if;
 select ord.* into o from public.orders ord join public.sala_session_orders so on so.order_id=ord.id
 join public.order_items oi on oi.order_id=ord.id where so.session_id=p_session and oi.id=p_item for update of ord;
 if not found or o.order_type<>'dine_in' or o.payment_status<>'unpaid'
 or o.status not in ('received','accepted','preparing')
 then raise exception 'Order unavailable for rapid void' using errcode='22023';end if;
 select * into i from public.order_items where id=p_item and order_id=o.id for update;
 if not found then raise exception 'Item unavailable' using errcode='22023';end if;
 if not exists(select 1 from public.sala_item_assignments where order_item_id=p_item and session_id=p_session)
 then raise exception 'Item assignment missing' using errcode='22023';end if;
 select dp.* into d from private.hw53_department_progress dp join private.hw53_item_departments x
 on x.order_id=dp.order_id and x.department=dp.department
 where x.order_item_id=p_item and x.order_id=o.id for update of dp;
 if not found or d.status not in ('received','accepted','preparing')
 then raise exception 'Department unavailable or ready: manager review required' using errcode='22023';end if;
 if d.revision is distinct from p_department_revision then raise exception 'Department changed; refresh' using errcode='40001';end if;
 select coalesce(sum(quantity),0),coalesce(sum(quantity*unit_price),0) into v_qty,v_amount
 from private.hw56_item_voids where order_item_id=p_item;
 historical_unit:=private.hw56_historical_unit(i.unit_price,i.selected_options,i.quantity,i.line_total);
 if v_amount is distinct from v_qty*historical_unit then raise exception 'Historical void amount mismatch' using errcode='22023';end if;
 if i.quantity-v_qty is distinct from p_expected_remaining then raise exception 'Item quantity changed; refresh' using errcode='40001';end if;
 bill:=private.sala_payment_summary(p_session);
 if not coalesce(not (bill->>'reconciliation_required')::boolean,false)
 or (bill->>'paid_cents')::bigint is distinct from 0::bigint
 then raise exception 'Bill reconciliation required' using errcode='22023';end if;
 select * into projected from private.hw56_session_projection where session_id=s.id;
 if not found or projected.projection_mismatch then raise exception 'Effective bill reconciliation required' using errcode='22023';end if;
 quote:=private.hw56_void_amount(i.quantity,historical_unit,i.line_total,v_qty,p_qty);
 return quote||jsonb_build_object('session_id',s.id,'order_id',o.id,'item_id',i.id,
 'department',d.department,'session_revision',s.revision,'department_revision',d.revision,
 'bill_total_cents',projected.projected_total_cents,'reason',p_reason,'reason_note',nullif(btrim(p_note),''));
end $function$
;
revoke all on function private.hw56_validate_void(uuid,uuid,bigint,bigint,bigint,integer,text,text) from public,anon,authenticated,service_role;

create table private.hw56_void_receipts (
 request_id uuid primary key references private.hw56_item_voids(request_id),
 request_payload jsonb not null,
 response_payload jsonb not null
);
alter table private.hw56_void_receipts enable row level security;
revoke all on private.hw56_void_receipts from public,anon,authenticated,service_role;

create function private.hw56_commit_void(p_request uuid,p_session uuid,p_item uuid,p_revision bigint,
 p_expected_remaining bigint,p_department_revision bigint,p_qty integer,p_reason text,p_note text)
returns jsonb language plpgsql security invoker set search_path='' as $fn$
declare payload jsonb; receipt private.hw56_void_receipts; quote jsonb;
 response jsonb; projected private.hw56_session_projection; new_revision bigint; dept_revision bigint;
begin
 if auth.uid() is null or not coalesce(public.staff_has_operation_access('waiter','view_tables'),false)
 or not coalesce(public.staff_has_operation_access('waiter','edit_order'),false)
 then raise exception 'Permission denied' using errcode='42501';end if;
 if p_request is null or p_session is null then raise exception 'Missing request identity' using errcode='22023';end if;
 payload:=jsonb_build_object('actor',auth.uid(),'session',p_session,'item',p_item,'revision',p_revision,
 'expected_remaining',p_expected_remaining,'department_revision',p_department_revision,'quantity',p_qty,'reason',p_reason,'note',nullif(btrim(p_note),''));
 -- Serialize by session before replay check; unique request ID guards cross-session collision.
 perform 1 from public.sala_table_sessions where id=p_session for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into receipt from private.hw56_void_receipts where request_id=p_request;
 if found then
  if receipt.request_payload is distinct from payload then raise exception 'Request identifier already used' using errcode='22023';end if;
  return receipt.response_payload;
 end if;
 quote:=private.hw56_validate_void(p_session,p_item,p_revision,p_expected_remaining,p_department_revision,p_qty,p_reason,p_note);
 insert into private.hw56_item_voids(request_id,session_id,order_item_id,actor_id,quantity,unit_price,reason,reason_note)
 values(p_request,p_session,p_item,auth.uid(),p_qty,(quote->>'unit_cents')::numeric/100,p_reason,nullif(btrim(p_note),''));
 update public.sala_table_sessions set revision=revision+1,updated_at=now() where id=p_session returning revision into new_revision;
 update private.hw53_department_progress set revision=revision+1,updated_at=now(),actor_id=auth.uid()
 where order_id=(quote->>'order_id')::uuid and department=quote->>'department' returning revision into dept_revision;
 if new_revision is distinct from p_revision+1 or dept_revision is distinct from p_department_revision+1
 then raise exception 'Revision invariant failed' using errcode='40001';end if;
 select * into projected from private.hw56_session_projection where session_id=p_session;
 if not found or projected.projection_mismatch or projected.projected_total_cents is distinct from
 (quote->>'bill_total_cents')::bigint-(quote->>'void_cents')::bigint
 then raise exception 'Post-void accounting mismatch' using errcode='22023';end if;
 response:=quote||jsonb_build_object('request_id',p_request,'session_revision',new_revision,
 'department_revision',dept_revision,'bill_total_cents',projected.projected_total_cents);
 insert into private.hw56_void_receipts(request_id,request_payload,response_payload) values(p_request,payload,response);
 return response;
end $fn$;
revoke all on function private.hw56_commit_void(uuid,uuid,uuid,bigint,bigint,bigint,integer,text,text) from public,anon,authenticated,service_role;
-- Do not grant execution or use for persistent orders before all legacy readers, payment guards,
-- department notices and UI are integrated. Intended solely for rollback-only owner tests.
