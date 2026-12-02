create table public.sala_cover_selection(
 session_id uuid primary key references public.sala_table_sessions(id),
 people integer[] not null default '{}',
 revision bigint not null default 1,
 updated_by uuid not null references public.profiles(id),
 updated_at timestamptz not null default now()
);
create table public.sala_cover_audit(
 id uuid primary key default gen_random_uuid(),
 session_id uuid not null references public.sala_table_sessions(id),
 actor_id uuid not null references public.profiles(id),
 before_people integer[] not null,
 after_people integer[] not null,
 created_at timestamptz not null default now()
);
alter table public.sala_cover_selection enable row level security;
alter table public.sala_cover_audit enable row level security;
revoke all on public.sala_cover_selection,public.sala_cover_audit from public,anon,authenticated;
grant select on public.sala_cover_selection,public.sala_cover_audit to authenticated;
create policy sala_cover_read on public.sala_cover_selection for select to authenticated using(public.staff_has_operation_access('waiter','view_tables') or public.staff_has_operation_access('cash','view_orders'));
create policy sala_cover_audit_read on public.sala_cover_audit for select to authenticated using(public.staff_has_operation_access('waiter','view_tables') or public.staff_has_operation_access('cash','view_orders'));
create function private.sala_set_covers(p_session uuid,p_revision bigint,p_people integer[]) returns public.sala_cover_selection language plpgsql security definer set search_path='' as $$
declare s public.sala_table_sessions; old_row public.sala_cover_selection; new_row public.sala_cover_selection; people integer[];
begin
if auth.uid() is null or not ((public.staff_has_operation_access('waiter','view_tables') and public.staff_has_operation_access('waiter','edit_order')) or (public.staff_has_operation_access('cash','view_orders') and public.staff_has_operation_access('cash','register_payment'))) then raise exception 'Permission denied' using errcode='42501';end if;
select * into s from public.sala_table_sessions where id=p_session and closed_at is null for update;
if s.id is null then raise exception 'Session unavailable';end if;
select * into old_row from public.sala_cover_selection where session_id=p_session for update;
if coalesce(old_row.revision,0) is distinct from p_revision then raise exception 'Cover selection changed' using errcode='40001';end if;
if exists(select 1 from public.sala_session_orders so join public.orders o on o.id=so.order_id where so.session_id=p_session and o.status<>'cancelled' and o.payment_status is distinct from 'unpaid') then raise exception 'Payment already registered: authorized adjustment required';end if;
select coalesce(array_agg(distinct x order by x),'{}'::integer[]) into people from unnest(coalesce(p_people,'{}'::integer[])) x;
if exists(select 1 from unnest(people) x where x is null or x<1 or x>s.covers) then raise exception 'Invalid person';end if;
insert into public.sala_cover_selection(session_id,people,updated_by) values(p_session,people,auth.uid())
on conflict(session_id) do update set people=excluded.people,revision=public.sala_cover_selection.revision+1,updated_by=excluded.updated_by,updated_at=now() returning * into new_row;
insert into public.sala_cover_audit(session_id,actor_id,before_people,after_people) values(p_session,auth.uid(),coalesce(old_row.people,'{}'::integer[]),people);
return new_row;
end $$;
revoke all on function private.sala_set_covers(uuid,bigint,integer[]) from public,anon,authenticated;
grant execute on function private.sala_set_covers(uuid,bigint,integer[]) to authenticated;
create function public.sala_set_covers(p_session uuid,p_revision bigint,p_people integer[]) returns public.sala_cover_selection language sql security invoker set search_path='' as $$select private.sala_set_covers(p_session,p_revision,p_people)$$;
revoke all on function public.sala_set_covers(uuid,bigint,integer[]) from public,anon,authenticated;
grant execute on function public.sala_set_covers(uuid,bigint,integer[]) to authenticated;