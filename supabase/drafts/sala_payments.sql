create table public.sala_payments(
 id uuid primary key default gen_random_uuid(),
 request_id uuid not null unique,
 session_id uuid not null references public.sala_table_sessions(id),
 amount_cents bigint not null check(amount_cents>0),
 method text not null check(method in ('cash','pos')),
 actor_id uuid not null references public.profiles(id),
 created_at timestamptz not null default now()
);
alter table public.sala_payments enable row level security;
revoke all on public.sala_payments from public,anon,authenticated;
grant select on public.sala_payments to authenticated;
create policy sala_payments_read on public.sala_payments for select to authenticated using(public.staff_has_operation_access('cash','view_orders') or public.staff_has_operation_access('waiter','view_tables'));
create function private.sala_payment_summary(p_session uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare b jsonb; paid bigint; total bigint;
begin
b:=private.sala_bill(p_session);
select coalesce(sum(amount_cents),0)::bigint into paid from public.sala_payments where session_id=p_session;
total:=(b->>'total_cents')::bigint;
return b||jsonb_build_object('paid_cents',paid,'remaining_cents',greatest(total-paid,0),'overpaid_cents',greatest(paid-total,0),'payment_enabled',false);
end $$;
create function private.sala_register_payment(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint) returns public.sala_payments language plpgsql security definer set search_path='' as $$
declare s public.sala_table_sessions; r public.sala_payments; b jsonb;
begin
if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
if p_request is null or p_amount is null or p_amount<=0 or p_method is null or p_method not in ('cash','pos') then raise exception 'Invalid payment';end if;
select * into s from public.sala_table_sessions where id=p_session for update;
if s.id is null then raise exception 'Session unavailable';end if;
select * into r from public.sala_payments where request_id=p_request;
if r.id is not null then
if r.session_id is distinct from p_session or r.amount_cents is distinct from p_amount or r.method is distinct from p_method or r.actor_id is distinct from auth.uid() then raise exception 'Request identifier already used';end if;
return r;
end if;
if s.closed_at is not null then raise exception 'Session closed';end if;
b:=private.sala_payment_summary(p_session);
if (b->>'reconciliation_required')::boolean or (b->>'overpaid_cents')::bigint>0 then raise exception 'Reconciliation required';end if;
if (b->>'total_cents')::bigint is distinct from p_expected_total or (b->>'paid_cents')::bigint is distinct from p_expected_paid then raise exception 'Bill changed' using errcode='40001';end if;
if p_amount>(b->>'remaining_cents')::bigint then raise exception 'Amount exceeds balance';end if;
insert into public.sala_payments(request_id,session_id,amount_cents,method,actor_id) values(p_request,p_session,p_amount,p_method,auth.uid()) returning * into r;
return r;
end $$;
create function private.sala_guard_paid_changes() returns trigger language plpgsql security definer set search_path='' as $$
declare sid uuid;
begin
if TG_OP='DELETE' then sid:=old.session_id;else sid:=new.session_id;end if;
perform 1 from public.sala_table_sessions where id=sid for update;
if exists(select 1 from public.sala_payments where session_id=sid) then raise exception 'Payment recorded: accounting adjustment required';end if;
if TG_OP='DELETE' then return old;else return new;end if;
end $$;
create trigger sala_paid_cover_guard before insert or update or delete on public.sala_cover_selection for each row execute function private.sala_guard_paid_changes();
create trigger sala_paid_assignment_guard before update or delete on public.sala_item_assignments for each row execute function private.sala_guard_paid_changes();
create trigger sala_paid_order_link_guard before insert or update or delete on public.sala_session_orders for each row execute function private.sala_guard_paid_changes();
revoke all on function private.sala_guard_paid_changes() from public,anon,authenticated;
revoke all on function private.sala_payment_summary(uuid),private.sala_register_payment(uuid,uuid,bigint,text,bigint,bigint) from public,anon,authenticated;
grant execute on function private.sala_payment_summary(uuid),private.sala_register_payment(uuid,uuid,bigint,text,bigint,bigint) to authenticated;
create function public.sala_payment_summary(p_session uuid) returns jsonb language sql stable security invoker set search_path='' as $$select private.sala_payment_summary(p_session)$$;
create function public.sala_register_payment(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint) returns public.sala_payments language sql security invoker set search_path='' as $$select private.sala_register_payment(p_session,p_request,p_amount,p_method,p_expected_total,p_expected_paid)$$;
revoke all on function public.sala_payment_summary(uuid),public.sala_register_payment(uuid,uuid,bigint,text,bigint,bigint) from public,anon,authenticated;
grant execute on function public.sala_payment_summary(uuid),public.sala_register_payment(uuid,uuid,bigint,text,bigint,bigint) to authenticated;