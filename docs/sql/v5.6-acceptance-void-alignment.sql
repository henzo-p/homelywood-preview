-- ONLY Supabase staging branch v53-integration-acceptance, ref szteaeceblbxplnpnrpt.
-- Preserve V5.4 automatic closure and permission wrappers. No public mutation.
-- V5.6 phase 1: private staging-only foundation; no public endpoint or order mutation.
-- Install exclusively on homelywood-staging. Existing bill readers are untouched.
create table private.hw56_item_voids (
 request_id uuid primary key,
 session_id uuid not null references public.sala_table_sessions(id),
 order_item_id uuid not null references public.order_items(id),
 actor_id uuid not null references auth.users(id),
 quantity integer not null check (quantity > 0),
 unit_price numeric not null check (unit_price >= 0 and unit_price=round(unit_price,2)),
 reason text not null check (reason in ('customer_changed_mind','order_error','unavailable','preparation_error','other')),
 reason_note text check (char_length(reason_note)<=500),
 created_at timestamptz not null default now(),
 check (reason <> 'other' or nullif(btrim(reason_note),'') is not null)
);
alter table private.hw56_item_voids enable row level security;
revoke all on private.hw56_item_voids from public, anon, authenticated, service_role;
create index hw56_item_voids_item_idx on private.hw56_item_voids(order_item_id);
create index hw56_item_voids_session_idx on private.hw56_item_voids(session_id);
create view private.hw56_effective_items with (security_invoker=true) as
select i.*, coalesce(v.voided_quantity,0) as voided_quantity,
 i.quantity-coalesce(v.voided_quantity,0) as effective_quantity,
 i.line_total-coalesce(v.voided_amount,0) as effective_line_total
from public.order_items i
left join lateral (
 select sum(quantity) as voided_quantity, sum(quantity*unit_price) as voided_amount
 from private.hw56_item_voids where order_item_id=i.id
) v on true;
revoke all on private.hw56_effective_items from public, anon, authenticated, service_role;

create function private.hw56_void_amount(p_original_qty integer, p_unit_price numeric,
 p_original_total numeric, p_already_voided bigint, p_requested integer)
returns jsonb language plpgsql immutable security invoker set search_path='' as $fn$
declare remaining bigint; unit_cents bigint;
begin
 if p_original_qty is null or p_original_qty<=0 or p_unit_price is null
 or p_unit_price<0 or p_unit_price<>round(p_unit_price,2)
 or p_original_total is distinct from p_original_qty*p_unit_price
 or p_already_voided is null or p_already_voided<0 or p_already_voided>p_original_qty
 or p_requested is null or p_requested<=0 or p_requested>p_original_qty-p_already_voided
 then raise exception 'Invalid void quantity or historical price' using errcode='22023'; end if;
 remaining:=p_original_qty-p_already_voided-p_requested;
 unit_cents:=round(p_unit_price*100)::bigint;
 return jsonb_build_object('void_quantity',p_requested,'remaining_quantity',remaining,
 'unit_cents',unit_cents,'void_cents',p_requested*unit_cents,'remaining_cents',remaining*unit_cents);
end $fn$;
revoke all on function private.hw56_void_amount(integer,numeric,numeric,bigint,integer) from public, anon, authenticated, service_role;

-- Internal validation kernel. Locks in the same order as existing checkout and department RPCs.
-- No write path: later integration must invoke this and commit ledger/revisions/notifications together.
create function private.hw56_validate_void(p_session uuid,p_item uuid,p_revision bigint,
 p_expected_remaining bigint,p_department_revision bigint,p_qty integer,p_reason text,p_note text)
returns jsonb language plpgsql security invoker set search_path='' as $fn$
declare s public.sala_table_sessions; o public.orders; i public.order_items;
 d private.hw53_department_progress; v_qty bigint; v_amount numeric; bill jsonb; quote jsonb;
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
 if v_amount is distinct from v_qty*i.unit_price then raise exception 'Historical void amount mismatch' using errcode='22023';end if;
 if i.quantity-v_qty is distinct from p_expected_remaining then raise exception 'Item quantity changed; refresh' using errcode='40001';end if;
 bill:=private.sala_payment_summary(p_session);
 if not coalesce(not (bill->>'reconciliation_required')::boolean,false)
 or (bill->>'paid_cents')::bigint is distinct from 0::bigint
 then raise exception 'Bill reconciliation required' using errcode='22023';end if;
 quote:=private.hw56_void_amount(i.quantity,i.unit_price,i.line_total,v_qty,p_qty);
 return quote||jsonb_build_object('session_id',s.id,'order_id',o.id,'item_id',i.id,
 'department',d.department,'session_revision',s.revision,'department_revision',d.revision,
 'bill_total_cents',(bill->>'total_cents')::bigint,'reason',p_reason,'reason_note',nullif(btrim(p_note),''));
end $fn$;
revoke all on function private.hw56_validate_void(uuid,uuid,bigint,bigint,bigint,integer,text,text) from public, anon, authenticated, service_role;

-- V5.6 phase 2: private projections; staging only.
-- No replacement of live readers, no public API, no mutation.
create view private.hw56_effective_order_totals with (security_invoker=true) as
select so.session_id,o.id as order_id,o.status,
 round(o.total*100)::bigint as recorded_order_cents,
 coalesce(sum(round(i.line_total*100)::bigint),0)::bigint as original_cents,
 coalesce(sum(round(i.effective_line_total*100)::bigint),0)::bigint as effective_cents,
 coalesce(sum(round((i.line_total-i.effective_line_total)*100)::bigint),0)::bigint as void_cents,
 count(*) filter(where i.id is not null and (i.effective_quantity<0 or i.effective_line_total<0
 or (i.voided_quantity>0 and i.effective_line_total<>i.effective_quantity*i.unit_price))) as invalid_effective_lines
from public.sala_session_orders so join public.orders o on o.id=so.order_id
left join private.hw56_effective_items i on i.order_id=o.id
where o.status<>'cancelled'
group by so.session_id,o.id,o.status,o.total;
revoke all on private.hw56_effective_order_totals from public,anon,authenticated,service_role;

create view private.hw56_effective_allocations with (security_invoker=true) as
with lines as (
 select so.session_id,i.id as order_item_id,round(i.effective_line_total*100)::bigint as cents,
 a.person_number,coalesce(a.shared_people,'{}'::integer[]) as shared,
 a.order_item_id is null as missing_assignment
 from public.sala_session_orders so join public.orders o on o.id=so.order_id
 join private.hw56_effective_items i on i.order_id=o.id
 left join public.sala_item_assignments a on a.order_item_id=i.id and a.session_id=so.session_id
 where o.status<>'cancelled'
)
select session_id,order_item_id,coalesce(person_number,0) as person,cents,missing_assignment
from lines where cardinality(shared)=0
union all
select l.session_id,l.order_item_id,x.person,
 l.cents/cardinality(l.shared)+case when x.ord<=mod(l.cents,cardinality(l.shared)) then 1 else 0 end,
 l.missing_assignment
from lines l cross join lateral unnest(l.shared) with ordinality as x(person,ord)
where cardinality(l.shared)>0;
revoke all on private.hw56_effective_allocations from public,anon,authenticated,service_role;

create view private.hw56_effective_department_lines with (security_invoker=true) as
select so.session_id,o.id as order_id,d.department,d.revision,d.status as department_status,
 i.id as order_item_id,i.product_name,i.quantity as original_quantity,
 i.voided_quantity,i.effective_quantity,i.selected_options,i.notes,
 coalesce((select jsonb_agg(jsonb_build_object('request_id',v.request_id,'quantity',v.quantity,
 'reason',v.reason,'reason_note',v.reason_note,'created_at',v.created_at) order by v.created_at,v.request_id)
 from private.hw56_item_voids v where v.order_item_id=i.id),'[]'::jsonb) as void_history
from public.sala_session_orders so join public.orders o on o.id=so.order_id
join private.hw56_effective_items i on i.order_id=o.id
join private.hw53_item_departments x on x.order_item_id=i.id and x.order_id=o.id
join private.hw53_department_progress d on d.order_id=o.id and d.department=x.department
where o.status<>'cancelled';
revoke all on private.hw56_effective_department_lines from public,anon,authenticated,service_role;

create view private.hw56_session_projection with (security_invoker=true) as
with order_totals as (
 select session_id,sum(recorded_order_cents)::bigint as recorded_cents,
 sum(original_cents)::bigint as original_cents,sum(effective_cents)::bigint as effective_cents,
 sum(void_cents)::bigint as void_cents,
 bool_or(recorded_order_cents<>original_cents or invalid_effective_lines>0) as order_mismatch
 from private.hw56_effective_order_totals group by session_id
), allocations as (
 select session_id,sum(cents)::bigint as allocated_cents,
 bool_or(missing_assignment) as missing_assignment
 from private.hw56_effective_allocations group by session_id
)
select s.id as session_id,s.revision,s.closed_at,
 coalesce(o.original_cents,0) as original_consumption_cents,
 coalesce(o.effective_cents,0) as effective_consumption_cents,
 coalesce(o.void_cents,0) as void_cents,
 coalesce(a.allocated_cents,0) as allocated_cents,
 150*coalesce(cardinality(c.people),0)::bigint as cover_cents,
 coalesce(o.effective_cents,0)+150*coalesce(cardinality(c.people),0)::bigint as projected_total_cents,
 coalesce(o.order_mismatch,false) or coalesce(a.missing_assignment,false)
 or coalesce(o.effective_cents,0)<>coalesce(a.allocated_cents,0)
 or coalesce(o.recorded_cents,0)-coalesce(o.void_cents,0)<>coalesce(o.effective_cents,0)
 as projection_mismatch
from public.sala_table_sessions s left join order_totals o on o.session_id=s.id
left join allocations a on a.session_id=s.id
left join public.sala_cover_selection c on c.session_id=s.id;
revoke all on private.hw56_session_projection from public,anon,authenticated,service_role;
-- projection_mismatch is only an additional consistency check, NOT a replacement for
-- sala_bill reconciliation checks (unlinked orders, legacy payment, legacy cover, etc.).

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

CREATE OR REPLACE FUNCTION private.hw54_bill_internal(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; result jsonb;
begin

select * into s from public.sala_table_sessions where id=p_session;
if s.id is null then raise exception 'Session unavailable';end if;
with linked as (
 select o.id,o.total,o.payment_status,o.cover_charge from public.sala_session_orders so join public.orders o on o.id=so.order_id where so.session_id=s.id and o.status<>'cancelled'
), lines as (
 select i.id,round(i.effective_line_total*100)::bigint cents,a.person_number,coalesce(a.shared_people,'{}'::integer[]) shared
 from linked l join private.hw56_effective_items i on i.order_id=l.id left join public.sala_item_assignments a on a.order_item_id=i.id and a.session_id=s.id
), allocation as (
 select coalesce(person_number,0) person,cents from lines where cardinality(shared)=0
 union all
 select x.person, (l.cents/cardinality(l.shared)) + case when x.ord<=mod(l.cents,cardinality(l.shared)) then 1 else 0 end from lines l cross join lateral unnest(l.shared) with ordinality as x(person,ord) where cardinality(l.shared)>0
), cover as (
 select coalesce((select people from public.sala_cover_selection where session_id=s.id),'{}'::integer[]) people
), person_totals as (
 select n person,coalesce((select sum(a.cents) from allocation a where a.person=n),0)::bigint consumption_cents,case when n=any(c.people) then 150 else 0 end cover_cents
 from generate_series(0,s.covers) n cross join cover c
), totals as (
 select coalesce(sum(consumption_cents),0)::bigint consumption_cents,coalesce(sum(cover_cents),0)::bigint cover_cents,jsonb_agg(jsonb_build_object('person',person,'consumption_cents',consumption_cents,'cover_cents',cover_cents,'total_cents',consumption_cents+cover_cents) order by person) people from person_totals
), issues as (
 select
 (select count(*) from public.orders o where o.order_type='dine_in' and o.table_number=s.table_number and o.status not in ('cancelled','completed') and not exists(select 1 from public.sala_session_orders so where so.order_id=o.id)) unlinked_orders,
 (select count(*) from lines where person_number is null) missing_assignments,
 (select count(*) from linked where payment_status is distinct from 'unpaid') legacy_payment_orders,
 (select count(*) from linked where cover_charge<>0) legacy_cover_orders,
 (select coalesce(sum(round(total*100)::bigint),0) from linked) - coalesce((select sum(void_cents) from private.hw56_effective_order_totals where session_id=s.id),0) order_cents,
 coalesce((select projection_mismatch from private.hw56_session_projection where session_id=s.id),true) projection_mismatch
)
select jsonb_build_object('session_id',s.id,'table_number',s.table_number,'session_revision',s.revision,'closed_at',s.closed_at,'person_count',s.covers,'cover_revision',coalesce((select revision from public.sala_cover_selection where session_id=s.id),0),'people',t.people,'consumption_cents',t.consumption_cents,'cover_cents',t.cover_cents,'total_cents',t.consumption_cents+t.cover_cents,'unlinked_orders',i.unlinked_orders,'missing_assignments',i.missing_assignments,'legacy_payment_orders',i.legacy_payment_orders,'legacy_cover_orders',i.legacy_cover_orders,'order_total_mismatch',i.order_cents<>t.consumption_cents or i.projection_mismatch,'reconciliation_required',i.unlinked_orders>0 or i.missing_assignments>0 or i.legacy_payment_orders>0 or i.legacy_cover_orders>0 or i.order_cents<>t.consumption_cents or i.projection_mismatch,'payment_enabled',false) into result from totals t cross join issues i;
return result;
end $function$
;
CREATE OR REPLACE FUNCTION private.hw53_cash_detail(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE b jsonb; lines jsonb; line_cents bigint;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') then raise exception 'Permission denied' using errcode='42501';end if;
 b:=private.sala_payment_summary(p_session);
 SELECT coalesce(jsonb_agg(jsonb_build_object(
 'order_number',o.order_number,'product_name',i.product_name,'bacco_code',p.bacco_code,
 'quantity',i.effective_quantity,'base_cents',round(i.unit_price*100)::bigint,'line_cents',round(i.effective_line_total*100)::bigint,
 'item_id',i.id,'original_quantity',i.quantity,'voided_quantity',i.voided_quantity,'original_line_cents',round(i.line_total*100)::bigint,
 'options',i.selected_options,'notes',i.notes,'person',a.person_number,'shared_people',a.shared_people
 ) ORDER BY o.order_number,i.created_at,i.id),'[]'::jsonb),coalesce(sum(round(i.effective_line_total*100)::bigint),0)
 INTO lines,line_cents
 FROM public.sala_session_orders so JOIN public.orders o ON o.id=so.order_id
 JOIN private.hw56_effective_items i ON i.order_id=o.id LEFT JOIN public.products p ON p.id=i.product_id
 LEFT JOIN public.sala_item_assignments a ON a.order_item_id=i.id AND a.session_id=so.session_id
 WHERE so.session_id=p_session AND o.status<>'cancelled';
 RETURN jsonb_build_object('bill',b,'lines',lines,'lines_match',line_cents=(b->>'consumption_cents')::bigint,'code_notice','Current catalog codes; not historical code snapshots');
END $function$
;
-- V5.6 staging only: persistent department acknowledgement, no public API.
-- Every ledger entry is a notice; acknowledgement does not delete history.
create table private.hw56_void_acknowledgements (
 request_id uuid primary key references private.hw56_item_voids(request_id),
 actor_id uuid not null references auth.users(id),
 acknowledged_at timestamptz not null default now()
);
alter table private.hw56_void_acknowledgements enable row level security;
revoke all on private.hw56_void_acknowledgements from public,anon,authenticated,service_role;

create view private.hw56_void_notices with (security_invoker=true) as
select v.request_id,v.session_id,i.order_id,o.order_number,o.table_number,
 x.department,i.id as item_id,i.product_name,v.quantity as void_quantity,
 v.reason,v.reason_note,v.created_at,v.actor_id,
 a.actor_id as acknowledged_by,a.acknowledged_at
from private.hw56_item_voids v
join public.order_items i on i.id=v.order_item_id
join public.orders o on o.id=i.order_id
join private.hw53_item_departments x on x.order_item_id=i.id and x.order_id=o.id
left join private.hw56_void_acknowledgements a on a.request_id=v.request_id;
revoke all on private.hw56_void_notices from public,anon,authenticated,service_role;

create function private.hw56_department_void_notices(p_department text)
returns jsonb language plpgsql stable security invoker set search_path='' as $fn$
declare result jsonb;
begin
 if not private.hw53_department_allowed(p_department,'view_orders') then
 raise exception 'Department not authorized' using errcode='42501';end if;
 select coalesce(jsonb_agg(jsonb_build_object('request_id',n.request_id,'order_id',n.order_id,
 'order_number',n.order_number,'table_number',n.table_number,'item_id',n.item_id,
 'product_name',n.product_name,'void_quantity',n.void_quantity,'reason',n.reason,
 'reason_note',n.reason_note,'created_at',n.created_at) order by n.created_at,n.request_id),'[]'::jsonb)
 into result from private.hw56_void_notices n
 where n.department=p_department and n.acknowledged_at is null;
 return result;
end $fn$;
revoke all on function private.hw56_department_void_notices(text) from public,anon,authenticated,service_role;

create function private.hw56_ack_void_notice(p_request uuid,p_department text)
returns jsonb language plpgsql security invoker set search_path='' as $fn$
declare n private.hw56_void_notices; a private.hw56_void_acknowledgements;
begin
 if not private.hw53_department_allowed(p_department,'view_orders')
 or not private.hw53_department_allowed(p_department,'update_order_status') then
 raise exception 'Department operation not authorized' using errcode='42501';end if;
 select * into n from private.hw56_void_notices where request_id=p_request and department=p_department;
 if not found then raise exception 'Notice unavailable' using errcode='22023';end if;
 perform 1 from public.sala_table_sessions where id=n.session_id for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 insert into private.hw56_void_acknowledgements(request_id,actor_id) values(p_request,auth.uid())
 on conflict(request_id) do nothing;
 select * into a from private.hw56_void_acknowledgements where request_id=p_request;
 return jsonb_build_object('request_id',a.request_id,'acknowledged_by',a.actor_id,'acknowledged_at',a.acknowledged_at);
end $fn$;
revoke all on function private.hw56_ack_void_notice(uuid,text) from public,anon,authenticated,service_role;
-- Acknowledging a notice is not marking food ready or served.
-- No state changes here: full-void department completion and public UI are separate gates.

-- V5.6 Sala read snapshot; staging only. No mutation endpoint.
create function private.hw56_sala_snapshot()
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare result jsonb;
begin
 if auth.uid() is null or not coalesce(public.staff_has_operation_access('waiter','view_tables'),false)
 then raise exception 'Sala operation not authorized' using errcode='42501';end if;
 select jsonb_build_object(
 'sessions',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'table_number',s.table_number,'covers',s.covers,'responsible_id',s.responsible_id,'revision',s.revision,'opened_at',s.opened_at)) from public.sala_table_sessions s where s.closed_at is null),'[]'::jsonb),
 'orders',coalesce((select jsonb_agg(jsonb_build_object('id',o.id,'order_number',o.order_number,'table_number',o.table_number,'status',o.status,'payment_status',o.payment_status,'total',o.total-coalesce(v.amount,0),'original_total',o.total,'assigned_waiter',o.assigned_waiter,'created_at',o.created_at) order by o.created_at desc,o.id)
 from public.orders o left join lateral(select sum(l.quantity*l.unit_price) amount from private.hw56_item_voids l join public.order_items i on i.id=l.order_item_id where i.order_id=o.id) v on true
 where o.order_type='dine_in' and o.status not in ('completed','cancelled')),'[]'::jsonb),
 'assignments',coalesce((select jsonb_agg(jsonb_build_object('session_id',a.session_id,'person_number',a.person_number,'shared_people',a.shared_people,'revision',a.revision,'order_item_id',a.order_item_id,
 'order_items',jsonb_build_object('id',i.id,'product_name',i.product_name,'quantity',i.effective_quantity,'line_total',i.effective_line_total,'order_id',i.order_id,'original_quantity',i.quantity,'voided_quantity',i.voided_quantity,'original_line_total',i.line_total,'selected_options',i.selected_options,'notes',i.notes,
 'orders',jsonb_build_object('status',o.status,'payment_status',o.payment_status)),
 'department',d.department,'department_revision',d.revision,'department_status',d.department_status))
 from public.sala_item_assignments a join public.sala_table_sessions s on s.id=a.session_id and s.closed_at is null
 join private.hw56_effective_items i on i.id=a.order_item_id join public.orders o on o.id=i.order_id
 join public.sala_session_orders so on so.order_id=o.id and so.session_id=s.id
 left join private.hw56_effective_department_lines d on d.order_item_id=i.id and d.session_id=s.id
 where o.order_type='dine_in' and o.status<>'cancelled'),'[]'::jsonb)
 ) into result;
 return result;
end $fn$;
revoke all on function private.hw56_sala_snapshot() from public,anon,authenticated,service_role;
grant execute on function private.hw56_sala_snapshot() to authenticated;
create function public.hw56_sala_snapshot() returns jsonb language sql stable security invoker set search_path='' as $fn$ select private.hw56_sala_snapshot() $fn$;
revoke all on function public.hw56_sala_snapshot() from public,anon,authenticated,service_role;
grant execute on function public.hw56_sala_snapshot() to authenticated;


alter table private.hw53_department_progress drop constraint hw53_department_progress_status_check;
alter table private.hw53_department_progress add constraint hw53_department_progress_status_check check(status in ('received','accepted','preparing','ready','voided'));
CREATE OR REPLACE FUNCTION private.hw53_aggregate_department_state(p_states text[])
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
 SELECT CASE
 WHEN coalesce(cardinality(p_states),0)=0 OR EXISTS(SELECT 1 FROM unnest(p_states) s WHERE s IS NULL OR s NOT IN ('received','accepted','preparing','ready','voided')) THEN NULL
 WHEN 'received'=ANY(p_states) THEN 'received'
 WHEN 'accepted'=ANY(p_states) THEN 'accepted'
 WHEN 'preparing'=ANY(p_states) THEN 'preparing'
 WHEN 'ready'=ANY(p_states) THEN 'ready'
 ELSE 'cancelled' END
$function$
;
CREATE OR REPLACE FUNCTION private.hw53_department_advance(p_order uuid, p_department text, p_revision bigint, p_status text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE sid uuid; s public.sala_table_sessions; o public.orders; d private.hw53_department_progress; combined text;
BEGIN
 IF NOT private.hw53_department_allowed(p_department,'view_orders') OR NOT private.hw53_department_allowed(p_department,'update_order_status') THEN RAISE EXCEPTION 'Department operation not authorized' USING errcode='42501'; END IF;
 IF p_revision IS NULL OR p_status IS NULL OR p_status NOT IN ('accepted','preparing','ready') THEN RAISE EXCEPTION 'Invalid transition' USING errcode='22023'; END IF;
 SELECT session_id INTO sid FROM public.sala_session_orders WHERE order_id=p_order;
 SELECT * INTO s FROM public.sala_table_sessions WHERE id=sid FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Session unavailable' USING errcode='22023'; END IF;
 SELECT * INTO o FROM public.orders WHERE id=p_order AND order_type='dine_in' FOR UPDATE;
 IF NOT FOUND OR (o.status NOT IN ('received','accepted','preparing','ready') AND NOT (s.closed_at IS NOT NULL AND o.status='completed')) THEN RAISE EXCEPTION 'Order unavailable' USING errcode='22023'; END IF;
 SELECT * INTO d FROM private.hw53_department_progress WHERE order_id=p_order AND department=p_department FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Department unavailable' USING errcode='22023'; END IF;
 IF d.status=p_status AND d.revision=p_revision+1 THEN RETURN jsonb_build_object('status',d.status,'revision',d.revision,'order_status',o.status); END IF;
 IF s.closed_at IS NOT NULL THEN RAISE EXCEPTION 'Session unavailable' USING errcode='22023'; END IF;
 IF exists(select 1 from private.hw56_void_notices n where n.order_id=p_order and n.department=p_department and n.acknowledged_at is null) then raise exception 'Pending void notices: acknowledge first' using errcode='22023';end if;
 IF d.status='voided' OR NOT EXISTS(select 1 from private.hw56_effective_department_lines i where i.order_id=p_order and i.department=p_department and i.effective_quantity>0) THEN RAISE EXCEPTION 'No active items in department' USING errcode='22023';END IF;
 IF d.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'Department changed; refresh' USING errcode='40001'; END IF;
 IF NOT ((d.status='received' AND p_status='accepted') OR (d.status='accepted' AND p_status='preparing') OR (d.status='preparing' AND p_status='ready')) THEN RAISE EXCEPTION 'Invalid department transition' USING errcode='22023'; END IF;
 UPDATE private.hw53_department_progress SET status=p_status,revision=revision+1,actor_id=auth.uid(),updated_at=now()
 WHERE order_id=p_order AND department=p_department RETURNING * INTO d;
 SELECT private.hw53_aggregate_department_state(array_agg(status)) INTO combined FROM private.hw53_department_progress WHERE order_id=p_order;
 IF combined IS NULL THEN RAISE EXCEPTION 'Department state invalid' USING errcode='22023'; END IF;
 UPDATE public.orders SET status=combined,updated_at=now() WHERE id=p_order;
 INSERT INTO public.order_events(order_id,actor_id,event_type,details)
 VALUES(p_order,auth.uid(),'status_changed',jsonb_build_object('department',p_department,'department_status',p_status,'from',o.status,'to',combined,'department_revision',d.revision));
 IF p_status='ready' AND private.hw54_try_auto_close(s.id) THEN combined:='completed'; END IF;
 RETURN jsonb_build_object('status',d.status,'revision',d.revision,'order_status',combined);
END $function$
;
CREATE OR REPLACE FUNCTION private.hw53_department_queue(p_department text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
 IF NOT private.hw53_department_allowed(p_department,'view_orders') THEN RAISE EXCEPTION 'Department not authorized' USING errcode='42501'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object(
 'id',o.id,'order_number',o.order_number,'table_number',o.table_number,'order_type',o.order_type,
 'status',d.status,'revision',d.revision,'created_at',o.created_at,'notes',o.notes,
 'items',(SELECT jsonb_agg(jsonb_build_object('product_name',i.product_name,'quantity',i.effective_quantity,'selected_options',i.selected_options,'notes',i.notes,
 'item_id',i.id,'original_quantity',i.quantity,'voided_quantity',i.voided_quantity,
 'void_history',coalesce((select dl.void_history from private.hw56_effective_department_lines dl where dl.order_item_id=i.id and dl.department=p_department),'[]'::jsonb)) ORDER BY i.created_at,i.id)
 FROM private.hw53_item_departments x JOIN private.hw56_effective_items i ON i.id=x.order_item_id
 WHERE x.order_id=o.id AND x.department=p_department)
 ) ORDER BY o.created_at DESC,o.id),'[]'::jsonb) INTO result
 FROM private.hw53_department_progress d JOIN public.orders o ON o.id=d.order_id
 JOIN public.sala_session_orders so ON so.order_id=o.id JOIN public.sala_table_sessions s ON s.id=so.session_id
 WHERE d.department=p_department AND d.status<>'voided' AND o.order_type='dine_in' AND o.status IN ('received','accepted','preparing','ready') AND s.closed_at IS NULL;
 RETURN result;
END $function$
;
CREATE OR REPLACE FUNCTION private.sala_close_table(p_session uuid, p_revision bigint)
 RETURNS sala_table_sessions
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; b jsonb;
begin
if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','close_cash') then raise exception 'Permission denied' using errcode='42501';end if;
select * into s from public.sala_table_sessions where id=p_session for update;
if s.id is null then raise exception 'Session unavailable';end if;
if s.closed_at is not null then return s;end if;
if s.revision is distinct from p_revision then raise exception 'Session changed' using errcode='40001';end if;
if exists(select 1 from private.hw53_dine_requests where session_id=p_session and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
perform private.hw53_assert_unfrozen(p_session);
if exists(select 1 from private.hw56_void_notices n where n.session_id=p_session and n.acknowledged_at is null) then raise exception 'Pending void notices: acknowledge first' using errcode='22023';end if;
-- Lock order rows in the same session -> order order used by kitchen RPC.
perform o.id from public.orders o join public.sala_session_orders so on so.order_id=o.id where so.session_id=p_session order by o.id for update of o;
b:=private.sala_payment_summary(p_session);
if (b->>'reconciliation_required')::boolean or (b->>'remaining_cents')::bigint<>0 or (b->>'overpaid_cents')::bigint<>0 then raise exception 'Unsettled or inconsistent bill';end if;
if exists(select 1 from public.sala_transfer_requests where session_id=p_session and status='pending') then raise exception 'Pending responsibility transfer';end if;
if exists(select 1 from public.sala_session_orders so join public.orders o on o.id=so.order_id where so.session_id=p_session and o.status not in ('ready','completed','cancelled')) then raise exception 'Orders still in preparation';end if;
insert into public.sala_closure_audit(session_id,actor_id,bill_snapshot) values(p_session,auth.uid(),b);
update public.sala_table_sessions set closed_at=now(),updated_at=now(),revision=revision+1 where id=p_session returning * into s;
-- Complete only ready orders, preserve cancelled and already completed orders.
with finished as (
 update public.orders o set status='completed',updated_at=now()
 from public.sala_session_orders so where so.session_id=p_session and so.order_id=o.id and o.status='ready'
 returning o.id
)
insert into public.order_events(order_id,actor_id,event_type,details)
select id,auth.uid(),'status_changed',jsonb_build_object('from','ready','to','completed','reason','table_closed','session_id',p_session) from finished;
return s;
end $function$
;
CREATE OR REPLACE FUNCTION private.hw54_payment_summary_internal(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare b jsonb; paid bigint; total bigint; persons jsonb; general_paid bigint;
begin
b:=private.hw54_bill_internal(p_session);
select coalesce(sum(amount_cents),0)::bigint into paid from public.sala_payments where session_id=p_session;
total:=(b->>'total_cents')::bigint;
select coalesce(sum(amount_cents),0)::bigint into general_paid from public.sala_payments where session_id=p_session and person_number is null;
with person_rows as (
select x, (x->>'person')::integer as person, (x->>'total_cents')::bigint as gross,
coalesce((select sum(amount_cents) from public.sala_payments p where p.session_id=p_session and p.person_number=(x->>'person')::integer),0)::bigint as direct_paid
from jsonb_array_elements(b->'people') x
), allocated as (
select *, least(greatest(gross-direct_paid,0), greatest(general_paid-coalesce(sum(greatest(gross-direct_paid,0)) over(order by case when person=0 then 2147483647 else person end rows between unbounded preceding and 1 preceding),0),0))::bigint general_share from person_rows
)
select jsonb_agg(x||jsonb_build_object('paid_cents',direct_paid+general_share,'direct_paid_cents',direct_paid,'general_paid_cents',general_share,'remaining_cents',greatest(gross-direct_paid-general_share,0)) order by person) into persons from allocated;
b:=b||jsonb_build_object('people',persons,'general_paid_cents',general_paid);
return b||jsonb_build_object('paid_cents',paid,'remaining_cents',greatest(total-paid,0),'overpaid_cents',greatest(paid-total,0),'pending_void_notices',(select count(*) from private.hw56_void_notices n where n.session_id=p_session and n.acknowledged_at is null),'payment_enabled', not exists(select 1 from private.hw56_void_notices n where n.session_id=p_session and n.acknowledged_at is null) and (b->>'closed_at') is null and not (b->>'reconciliation_required')::boolean and total>paid and public.staff_has_operation_access('cash','view_orders') and public.staff_has_operation_access('cash','register_payment'));
end $function$
;
CREATE OR REPLACE FUNCTION private.hw54_try_auto_close(p_session uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE s public.sala_table_sessions; b jsonb;
BEGIN
 IF auth.uid() IS NULL THEN RETURN false; END IF;
 SELECT * INTO s FROM public.sala_table_sessions WHERE id=p_session FOR UPDATE;
 IF NOT FOUND OR s.closed_at IS NOT NULL OR s.session_kind IS DISTINCT FROM 'table' THEN RETURN false; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.sala_payments WHERE session_id=p_session AND amount_cents>0) THEN RETURN false; END IF;
 IF EXISTS(SELECT 1 FROM private.hw56_void_notices n WHERE n.session_id=p_session AND n.acknowledged_at IS NULL) THEN RETURN false; END IF;
 IF EXISTS(SELECT 1 FROM private.hw53_checkout_reservations WHERE session_id=p_session AND state='reserved')
 OR EXISTS(SELECT 1 FROM private.hw53_dine_requests WHERE session_id=p_session AND status='pending')
 OR EXISTS(SELECT 1 FROM public.sala_transfer_requests WHERE session_id=p_session AND status='pending') THEN RETURN false; END IF;
 PERFORM o.id FROM public.orders o JOIN public.sala_session_orders so ON so.order_id=o.id WHERE so.session_id=p_session ORDER BY o.id FOR UPDATE OF o;
 IF EXISTS(SELECT 1 FROM public.sala_session_orders so JOIN public.orders o ON o.id=so.order_id WHERE so.session_id=p_session AND o.status NOT IN ('ready','completed','cancelled')) THEN RETURN false; END IF;
 IF EXISTS(SELECT 1 FROM public.sala_roman_plans rp JOIN public.sala_roman_shares rs ON rs.plan_id=rp.id WHERE rp.session_id=p_session AND rp.cancelled_at IS NULL AND rs.amount_cents>0 AND rs.payment_id IS NULL) THEN RETURN false; END IF;
 b:=private.hw54_payment_summary_internal(p_session);
 IF coalesce((b->>'reconciliation_required')::boolean,true) OR (b->>'remaining_cents')::bigint IS DISTINCT FROM 0 OR (b->>'overpaid_cents')::bigint IS DISTINCT FROM 0 OR coalesce((b->>'paid_cents')::bigint,0)<=0 OR (b->>'total_cents')::bigint IS DISTINCT FROM (b->>'paid_cents')::bigint THEN RETURN false; END IF;
 INSERT INTO public.sala_closure_audit(session_id,actor_id,bill_snapshot) VALUES(p_session,auth.uid(),b||jsonb_build_object('closure_mode','automatic'));
 UPDATE public.sala_table_sessions SET closed_at=now(),updated_at=now(),revision=revision+1 WHERE id=p_session;
 WITH finished AS (
 UPDATE public.orders o SET status='completed',updated_at=now() FROM public.sala_session_orders so WHERE so.session_id=p_session AND so.order_id=o.id AND o.status='ready' RETURNING o.id)
 INSERT INTO public.order_events(order_id,actor_id,event_type,details) SELECT id,auth.uid(),'status_changed',jsonb_build_object('from','ready','to','completed','reason','table_auto_closed','session_id',p_session) FROM finished;
 RETURN true;
EXCEPTION WHEN OTHERS THEN
 RAISE WARNING 'HW54 automatic closure requires review (SQLSTATE %)', SQLSTATE;
 RETURN false;
END $function$
;
CREATE OR REPLACE FUNCTION private.hw56_ack_void_notice(p_request uuid, p_department text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare n private.hw56_void_notices; a private.hw56_void_acknowledgements; d private.hw53_department_progress; o public.orders; combined text; changed integer;
begin
 if not private.hw53_department_allowed(p_department,'view_orders')
 or not private.hw53_department_allowed(p_department,'update_order_status') then
 raise exception 'Department operation not authorized' using errcode='42501';end if;
 select * into n from private.hw56_void_notices where request_id=p_request and department=p_department;
 if not found then raise exception 'Notice unavailable' using errcode='22023';end if;
 perform 1 from public.sala_table_sessions where id=n.session_id for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into o from public.orders where id=n.order_id for update;
 select * into d from private.hw53_department_progress where order_id=n.order_id and department=p_department for update;
 if o.id is null or d.order_id is null then raise exception 'Order routing unavailable' using errcode='22023';end if;
 insert into private.hw56_void_acknowledgements(request_id,actor_id) values(p_request,auth.uid())
 on conflict(request_id) do nothing;
 get diagnostics changed=row_count;
 if changed=1 and d.status<>'voided' and not exists(select 1 from private.hw56_void_notices v where v.order_id=n.order_id and v.department=p_department and v.acknowledged_at is null)
 and exists(select 1 from private.hw56_effective_department_lines i where i.order_id=n.order_id and i.department=p_department)
 and not exists(select 1 from private.hw56_effective_department_lines i where i.order_id=n.order_id and i.department=p_department and i.effective_quantity<>0) then
  perform private.hw53_assert_unfrozen(n.session_id);
  perform private.hw53_assert_no_roman_plan(n.session_id);
  update private.hw53_department_progress set status='voided',revision=revision+1,actor_id=auth.uid(),updated_at=now() where order_id=n.order_id and department=p_department;
  select private.hw53_aggregate_department_state(array_agg(status)) into combined from private.hw53_department_progress where order_id=n.order_id;
  if combined is null then raise exception 'Invalid department state' using errcode='22023';end if;
  if combined='cancelled' and exists(select 1 from private.hw56_effective_items i where i.order_id=n.order_id and i.effective_quantity<>0) then raise exception 'Cannot cancel order with active items' using errcode='22023';end if;
  update public.orders set status=combined,updated_at=now() where id=n.order_id;
  update public.sala_table_sessions set revision=revision+1,updated_at=now() where id=n.session_id;
  insert into public.order_events(order_id,actor_id,event_type,details) values(n.order_id,auth.uid(),'status_changed',jsonb_build_object('department',p_department,'department_status','voided','from',o.status,'to',combined,'reason','all_department_items_voided'));
 end if;
 select * into a from private.hw56_void_acknowledgements where request_id=p_request;
 return jsonb_build_object('request_id',a.request_id,'acknowledged_by',a.actor_id,'acknowledged_at',a.acknowledged_at);
end $function$
;
revoke all on function private.hw56_ack_void_notice(uuid,text) from public,anon,authenticated,service_role;
-- Do not expose mutations. No direct data writes.
