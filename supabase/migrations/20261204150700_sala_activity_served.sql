-- Service acknowledgement is independent of department and payment status.
create table private.hw_sala_served_departments (
  order_id uuid not null,
  department text not null,
  ready_revision bigint not null,
  served_by uuid not null references public.profiles(id),
  served_at timestamptz not null default now(),
  primary key (order_id, department),
  foreign key (order_id, department)
    references private.hw53_department_progress(order_id, department)
);
alter table private.hw_sala_served_departments enable row level security;
revoke all on private.hw_sala_served_departments from public, anon, authenticated;

create function private.hw_sala_ready_to_serve()
returns table (order_id uuid, order_number text, table_number text, department text, revision bigint, ready_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if auth.uid() is null or not coalesce(public.staff_has_operation_access('waiter','view_tables'),false)
  then raise exception 'Sala access required' using errcode='42501'; end if;

  return query
    select o.id,o.order_number::text,s.table_number,d.department,d.revision,d.updated_at
    from private.hw53_department_progress d
    join public.orders o on o.id=d.order_id
    join public.sala_session_orders so on so.order_id=o.id
    join public.sala_table_sessions s on s.id=so.session_id
    where d.status='ready' and s.closed_at is null and o.order_type='dine_in'
      and o.status in ('received','accepted','preparing','ready')
      and not exists (
        select 1 from private.hw_sala_served_departments served
        where served.order_id=d.order_id and served.department=d.department
      )
    order by d.updated_at,o.id,d.department;
end;
$$;

create function private.hw_sala_confirm_served(p_order uuid, p_department text, p_revision bigint)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
  v_session uuid;
  v_progress private.hw53_department_progress;
begin
  if auth.uid() is null or not coalesce(public.staff_has_operation_access('waiter','view_tables'),false)
    or not coalesce(public.staff_has_operation_access('waiter','edit_order'),false)
  then raise exception 'Sala operation not allowed' using errcode='42501'; end if;
  if p_order is null or p_department is null or p_department not in ('kitchen','bar') or p_revision is null
  then raise exception 'Invalid service confirmation' using errcode='22023'; end if;

  select session_id into v_session from public.sala_session_orders where order_id=p_order;
  -- Use the same lock order as department updates and table closure.
  perform 1 from public.sala_table_sessions where id=v_session and closed_at is null for update;
  if not found then raise exception 'Table session unavailable' using errcode='22023'; end if;
  perform 1 from public.orders where id=p_order and order_type='dine_in'
    and status in ('received','accepted','preparing','ready') for update;
  if not found then raise exception 'Order unavailable' using errcode='22023'; end if;
  select * into v_progress from private.hw53_department_progress
    where order_id=p_order and department=p_department for update;
  if not found or v_progress.status is distinct from 'ready' or v_progress.revision is distinct from p_revision
  then raise exception 'Department status changed; refresh' using errcode='40001'; end if;

  insert into private.hw_sala_served_departments(order_id,department,ready_revision,served_by)
  values(p_order,p_department,p_revision,auth.uid())
  on conflict(order_id,department) do nothing;
  return true;
end;
$$;

create function public.hw_sala_ready_to_serve()
returns table (order_id uuid, order_number text, table_number text, department text, revision bigint, ready_at timestamptz)
language sql stable set search_path = ''
as $$ select * from private.hw_sala_ready_to_serve() $$;

create function public.hw_sala_confirm_served(p_order uuid, p_department text, p_revision bigint)
returns boolean language sql set search_path = ''
as $$ select private.hw_sala_confirm_served(p_order,p_department,p_revision) $$;

revoke all on function private.hw_sala_ready_to_serve(), private.hw_sala_confirm_served(uuid,text,bigint),
  public.hw_sala_ready_to_serve(), public.hw_sala_confirm_served(uuid,text,bigint) from public, anon, authenticated;
grant execute on function private.hw_sala_ready_to_serve(), private.hw_sala_confirm_served(uuid,text,bigint),
  public.hw_sala_ready_to_serve(), public.hw_sala_confirm_served(uuid,text,bigint) to authenticated;
