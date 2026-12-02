alter table public.sala_item_assignments add column shared_people integer[] not null default '{}', add column revision bigint not null default 1;
create table public.sala_assignment_audit(id uuid primary key default gen_random_uuid(),order_item_id uuid not null references public.order_items(id),session_id uuid not null references public.sala_table_sessions(id),actor_id uuid not null references public.profiles(id),before_assignment jsonb not null,after_assignment jsonb not null,created_at timestamptz not null default now());
alter table public.sala_assignment_audit enable row level security;
revoke all on public.sala_assignment_audit from public,anon,authenticated;
grant select on public.sala_assignment_audit to authenticated;
create policy sala_assignment_audit_read on public.sala_assignment_audit for select to authenticated using(public.staff_has_operation_access('waiter','view_tables'));
create function private.sala_reassign_item(p_item uuid,p_revision bigint,p_person integer,p_shared integer[]) returns public.sala_item_assignments language plpgsql security definer set search_path='' as $$
declare a public.sala_item_assignments; b public.sala_item_assignments; s public.sala_table_sessions; o public.orders; sid uuid; people integer[];
begin
if auth.uid() is null or not public.staff_has_operation_access('waiter','view_tables') or not public.staff_has_operation_access('waiter','edit_order') then raise exception 'Permission denied' using errcode='42501';end if;
select session_id into sid from public.sala_item_assignments where order_item_id=p_item;
select * into s from public.sala_table_sessions where id=sid and closed_at is null for update;
if s.id is null then raise exception 'Session unavailable';end if;
select * into a from public.sala_item_assignments where order_item_id=p_item for update;
if a.revision is distinct from p_revision then raise exception 'Assignment changed' using errcode='40001';end if;
select ord.* into o from public.orders ord join public.order_items i on i.order_id=ord.id where i.id=p_item for update of ord;
if o.id is null or o.payment_status is distinct from 'unpaid' or o.status in ('cancelled','completed') then raise exception 'Order not editable';end if;
select coalesce(array_agg(distinct x order by x),'{}'::integer[]) into people from unnest(coalesce(p_shared,'{}'::integer[])) x;
if p_person is null or p_person<0 or p_person>s.covers or exists(select 1 from unnest(people) x where x is null or x<1 or x>s.covers) or (cardinality(people)>0 and (p_person<>0 or cardinality(people)<2)) then raise exception 'Invalid allocation';end if;
update public.sala_item_assignments set person_number=p_person,shared_people=people,assigned_by=auth.uid(),assigned_at=now(),revision=revision+1 where order_item_id=p_item returning * into b;
insert into public.sala_assignment_audit(order_item_id,session_id,actor_id,before_assignment,after_assignment) values(p_item,s.id,auth.uid(),to_jsonb(a),to_jsonb(b));
return b;
end $$;
revoke all on function private.sala_reassign_item(uuid,bigint,integer,integer[]) from public,anon,authenticated;
grant execute on function private.sala_reassign_item(uuid,bigint,integer,integer[]) to authenticated;
create function public.sala_reassign_item(p_item uuid,p_revision bigint,p_person integer,p_shared integer[] default '{}') returns public.sala_item_assignments language sql security invoker set search_path='' as $$select private.sala_reassign_item(p_item,p_revision,p_person,p_shared)$$;
revoke all on function public.sala_reassign_item(uuid,bigint,integer,integer[]) from public,anon,authenticated;
grant execute on function public.sala_reassign_item(uuid,bigint,integer,integer[]) to authenticated;