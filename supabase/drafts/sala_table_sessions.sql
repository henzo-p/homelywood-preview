-- Staging only. Dedicated table sessions; no changes to legacy orders.
create table public.sala_table_sessions (
 id uuid primary key default gen_random_uuid(),
 table_number text not null check (table_number ~ '^[1-9][0-9]{0,3}$'),
 covers integer not null check (covers between 1 and 60),
 responsible_id uuid not null references public.profiles(id),
 opened_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 closed_at timestamptz,
 revision bigint not null default 1 check (revision >= 1)
);
create unique index sala_one_open_session_per_table on public.sala_table_sessions(table_number) where closed_at is null;
alter table public.sala_table_sessions enable row level security;
revoke all on public.sala_table_sessions from public, anon, authenticated;
grant select,insert,update on public.sala_table_sessions to authenticated;
create policy sala_session_read on public.sala_table_sessions for select to authenticated using (public.staff_has_operation_access('waiter','view_tables'));
create policy sala_session_open on public.sala_table_sessions for insert to authenticated with check (
 public.staff_has_operation_access('waiter','view_tables') and public.staff_has_operation_access('waiter','create_order') and responsible_id=(select auth.uid()) and closed_at is null and revision=1
);
create policy sala_session_update on public.sala_table_sessions for update to authenticated using (
 public.staff_has_operation_access('waiter','view_tables') and public.staff_has_operation_access('waiter','edit_order') and closed_at is null and (responsible_id=(select auth.uid()) or public.is_homelywood_manager())
) with check (
 public.staff_has_operation_access('waiter','view_tables') and public.staff_has_operation_access('waiter','edit_order') and closed_at is null and (responsible_id=(select auth.uid()) or public.is_homelywood_manager())
);
-- Column grants prevent bypassing the lifecycle/owner/revision rules.
revoke insert,update on public.sala_table_sessions from authenticated;
grant insert(table_number,covers,responsible_id),update(covers) on public.sala_table_sessions to authenticated;
create function public.sala_session_revision_guard() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.covers < old.covers then raise exception 'Covers cannot decrease during service'; end if;
 if new.covers <> old.covers then new.revision:=old.revision+1;new.updated_at:=now();end if;
 return new;
end $$;
revoke all on function public.sala_session_revision_guard() from public,anon,authenticated;
create trigger sala_session_revision_guard before update on public.sala_table_sessions for each row execute function public.sala_session_revision_guard();
create function public.sala_open_table(p_table_number text,p_covers integer) returns public.sala_table_sessions language plpgsql security invoker set search_path='' as $$
declare s public.sala_table_sessions;
begin
 if auth.uid() is null or not public.staff_has_operation_access('waiter','view_tables') or not public.staff_has_operation_access('waiter','create_order') then raise exception 'Not authorized' using errcode='42501';end if;
 if p_table_number is null or p_table_number !~ '^[1-9][0-9]{0,3}$' or p_covers is null or p_covers not between 1 and 60 then raise exception 'Invalid table or covers';end if;
 insert into public.sala_table_sessions(table_number,covers,responsible_id) values(p_table_number,p_covers,auth.uid())
 on conflict(table_number) where closed_at is null do nothing returning * into s;
 if s.id is null then select * into s from public.sala_table_sessions where table_number=p_table_number and closed_at is null;end if;
 if s.id is null then raise exception 'Session not available';end if;
 return s;
end $$;
create function public.sala_increase_covers(p_session_id uuid,p_revision bigint,p_covers integer) returns public.sala_table_sessions language plpgsql security invoker set search_path='' as $$
declare s public.sala_table_sessions;
begin
 if auth.uid() is null or not public.staff_has_operation_access('waiter','edit_order') then raise exception 'Not authorized' using errcode='42501';end if;
 if p_covers is null or p_covers not between 1 and 60 then raise exception 'Invalid covers';end if;
 update public.sala_table_sessions set covers=p_covers where id=p_session_id and revision=p_revision and closed_at is null and covers<p_covers returning * into s;
 if s.id is null then raise exception 'Session changed or update not authorized' using errcode='40001';end if;
 return s;
end $$;
revoke all on function public.sala_open_table(text,integer),public.sala_increase_covers(uuid,bigint,integer) from public,anon,authenticated;
grant execute on function public.sala_open_table(text,integer),public.sala_increase_covers(uuid,bigint,integer) to authenticated;
