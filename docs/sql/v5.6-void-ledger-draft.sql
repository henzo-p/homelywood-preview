-- V5.6 draft: NOT a deployable migration. No production execution.
-- Ledger foundation only; mutation RPC and all readers must be integrated before activation.
begin;
create table private.hw56_item_voids (
 request_id uuid primary key,
 session_id uuid not null references public.sala_table_sessions(id),
 order_item_id uuid not null references public.order_items(id),
 actor_id uuid not null references auth.users(id),
 quantity integer not null check (quantity > 0),
 unit_price numeric not null check (unit_price >= 0),
 reason text not null check (reason in ('customer_changed_mind','order_error','unavailable','preparation_error','other')),
 reason_note text,
 created_at timestamptz not null default now(),
 check (reason <> 'other' or nullif(btrim(reason_note),'') is not null)
);
alter table private.hw56_item_voids enable row level security;
revoke all on private.hw56_item_voids from public, anon, authenticated;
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
revoke all on private.hw56_effective_items from public, anon, authenticated;
-- Required before activation: atomic session lock, revision, request replay,
-- exact price invariant, remaining quantity validation, payment/reservation/roman guards,
-- permission checks, department revisions and notifications, all bill and UI readers.
-- Deliberately rollback: this draft cannot activate a partial implementation.
rollback;
