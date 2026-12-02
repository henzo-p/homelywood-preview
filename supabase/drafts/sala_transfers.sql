create table public.sala_transfer_requests(
 id uuid primary key default gen_random_uuid(),
 session_id uuid not null references public.sala_table_sessions(id),
 from_id uuid not null references public.profiles(id),
 to_id uuid not null references public.profiles(id),
 status text not null default 'pending' check(status in ('pending','accepted','rejected','cancelled')),
 created_at timestamptz not null default now(),
 resolved_at timestamptz,
 check(from_id<>to_id)
);
create unique index sala_one_pending_transfer on public.sala_transfer_requests(session_id) where status='pending';
alter table public.sala_transfer_requests enable row level security;
revoke all on public.sala_transfer_requests from public,anon,authenticated;
grant select on public.sala_transfer_requests to authenticated;
create policy sala_transfer_read on public.sala_transfer_requests for select to authenticated using(public.staff_has_operation_access('waiter','view_tables') and ((select auth.uid()) in (from_id,to_id) or public.is_homelywood_manager()));
create function private.sala_eligible_operator(p_id uuid) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.profiles p where p.id=p_id and p.active and (p.is_admin or ((exists(select 1 from public.staff_area_permissions a where a.user_id=p.id and a.area_key='waiter' and a.can_access) or (p.role='waiter' and not exists(select 1 from public.staff_area_permissions a where a.user_id=p.id and a.area_key='waiter'))) and (not exists(select 1 from public.staff_operation_permissions o where o.user_id=p.id and o.area_key='waiter') or (exists(select 1 from public.staff_operation_permissions o where o.user_id=p.id and o.area_key='waiter' and o.operation_key='view_tables' and o.can_execute) and exists(select 1 from public.staff_operation_permissions o where o.user_id=p.id and o.area_key='waiter' and o.operation_key='edit_order' and o.can_execute))))));
$$;
create function private.sala_transfer_targets() returns table(id uuid,display_name text) language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not public.staff_has_operation_access('waiter','view_tables') or not public.staff_has_operation_access('waiter','edit_order') then raise exception 'Not authorized' using errcode='42501';end if;
 return query select p.id,coalesce(nullif(trim(p.full_name),''),'Operatore '||left(p.id::text,8)) from public.profiles p where p.id<>auth.uid() and private.sala_eligible_operator(p.id) order by 2;
end $$;
create function private.sala_request_transfer(p_session_id uuid,p_to_id uuid) returns public.sala_transfer_requests language plpgsql security definer set search_path='' as $$
declare s public.sala_table_sessions; r public.sala_transfer_requests;
begin
 if auth.uid() is null or not public.staff_has_operation_access('waiter','view_tables') or not public.staff_has_operation_access('waiter','edit_order') then raise exception 'Not authorized' using errcode='42501';end if;
 select * into s from public.sala_table_sessions where id=p_session_id and closed_at is null for update;
 if s.id is null or s.responsible_id<>auth.uid() then raise exception 'Only current owner can request transfer' using errcode='42501';end if;
 if p_to_id is null or p_to_id=auth.uid() or not private.sala_eligible_operator(p_to_id) then raise exception 'Invalid recipient';end if;
 insert into public.sala_transfer_requests(session_id,from_id,to_id) values(s.id,auth.uid(),p_to_id) returning * into r;
 return r;
end $$;
create function private.sala_resolve_transfer(p_request_id uuid,p_action text) returns public.sala_transfer_requests language plpgsql security definer set search_path='' as $$
declare s public.sala_table_sessions; r public.sala_transfer_requests; sid uuid;
begin
 if auth.uid() is null or not public.staff_has_operation_access('waiter','view_tables') or not public.staff_has_operation_access('waiter','edit_order') then raise exception 'Not authorized' using errcode='42501';end if;
 select session_id into sid from public.sala_transfer_requests where id=p_request_id and (from_id=auth.uid() or to_id=auth.uid());
 if sid is null then raise exception 'Request unavailable' using errcode='42501';end if;
 select * into s from public.sala_table_sessions where id=sid for update;
 select * into r from public.sala_transfer_requests where id=p_request_id for update;
 if r.status<>'pending' then raise exception 'Already resolved';end if;
 if not ((p_action in ('accepted','rejected') and r.to_id=auth.uid()) or (p_action='cancelled' and r.from_id=auth.uid())) then raise exception 'Not authorized' using errcode='42501';end if;
 if p_action='accepted' then
 if s.closed_at is not null or s.responsible_id<>r.from_id or not private.sala_eligible_operator(r.to_id) then raise exception 'Session changed';end if;
 update public.sala_table_sessions set responsible_id=r.to_id,revision=revision+1,updated_at=now() where id=s.id;
 end if;
 update public.sala_transfer_requests set status=p_action,resolved_at=now() where id=r.id returning * into r;
 return r;
end $$;
revoke all on function private.sala_eligible_operator(uuid),private.sala_transfer_targets(),private.sala_request_transfer(uuid,uuid),private.sala_resolve_transfer(uuid,text) from public,anon,authenticated;
grant usage on schema private to authenticated;
grant execute on function private.sala_transfer_targets(),private.sala_request_transfer(uuid,uuid),private.sala_resolve_transfer(uuid,text) to authenticated;
create function public.sala_transfer_targets() returns table(id uuid,display_name text) language sql security invoker set search_path='' as $$select * from private.sala_transfer_targets()$$;
create function public.sala_request_transfer(p_session_id uuid,p_to_id uuid) returns public.sala_transfer_requests language sql security invoker set search_path='' as $$select * from private.sala_request_transfer(p_session_id,p_to_id)$$;
create function public.sala_resolve_transfer(p_request_id uuid,p_action text) returns public.sala_transfer_requests language sql security invoker set search_path='' as $$select * from private.sala_resolve_transfer(p_request_id,p_action)$$;
revoke all on function public.sala_transfer_targets(),public.sala_request_transfer(uuid,uuid),public.sala_resolve_transfer(uuid,text) from public,anon,authenticated;
grant execute on function public.sala_transfer_targets(),public.sala_request_transfer(uuid,uuid),public.sala_resolve_transfer(uuid,text) to authenticated;