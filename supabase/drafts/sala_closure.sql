create table public.sala_closure_audit(
session_id uuid primary key references public.sala_table_sessions(id),
actor_id uuid not null references public.profiles(id),
closed_at timestamptz not null default now(),
bill_snapshot jsonb not null
);
alter table public.sala_closure_audit enable row level security;
revoke all on public.sala_closure_audit from public,anon,authenticated;
grant select on public.sala_closure_audit to authenticated;
create policy sala_closure_read on public.sala_closure_audit for select to authenticated using(public.staff_has_operation_access('cash','view_orders') or public.staff_has_operation_access('waiter','view_tables'));
create function private.sala_close_table(p_session uuid,p_revision bigint) returns public.sala_table_sessions language plpgsql security definer set search_path='' as $$
declare s public.sala_table_sessions; b jsonb;
begin
if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','close_cash') then raise exception 'Permission denied' using errcode='42501';end if;
select * into s from public.sala_table_sessions where id=p_session for update;
if s.id is null then raise exception 'Session unavailable';end if;
if s.closed_at is not null then return s;end if;
if s.revision is distinct from p_revision then raise exception 'Session changed' using errcode='40001';end if;
b:=private.sala_payment_summary(p_session);
if (b->>'reconciliation_required')::boolean or (b->>'remaining_cents')::bigint<>0 or (b->>'overpaid_cents')::bigint<>0 then raise exception 'Unsettled or inconsistent bill';end if;
if exists(select 1 from public.sala_transfer_requests where session_id=p_session and status='pending') then raise exception 'Pending responsibility transfer';end if;
if exists(select 1 from public.sala_session_orders so join public.orders o on o.id=so.order_id where so.session_id=p_session and o.status not in ('ready','completed','cancelled')) then raise exception 'Orders still in preparation';end if;
insert into public.sala_closure_audit(session_id,actor_id,bill_snapshot) values(p_session,auth.uid(),b);
update public.sala_table_sessions set closed_at=now(),updated_at=now(),revision=revision+1 where id=p_session returning * into s;
return s;
end $$;
revoke all on function private.sala_close_table(uuid,bigint) from public,anon,authenticated;
grant execute on function private.sala_close_table(uuid,bigint) to authenticated;
create function public.sala_close_table(p_session uuid,p_revision bigint) returns public.sala_table_sessions language sql security invoker set search_path='' as $$select private.sala_close_table(p_session,p_revision)$$;
revoke all on function public.sala_close_table(uuid,bigint) from public,anon,authenticated;
grant execute on function public.sala_close_table(uuid,bigint) to authenticated;