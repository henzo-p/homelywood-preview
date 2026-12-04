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
