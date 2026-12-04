create table private.sala_assigned_order_attempts (
  actor_id uuid not null,
  request_id uuid not null,
  fingerprint bytea not null,
  order_id uuid,
  error_code text,
  created_at timestamptz not null default now(),
  primary key (actor_id, request_id),
  check (order_id is null or error_code is null)
);

alter table private.sala_assigned_order_attempts enable row level security;
revoke all on private.sala_assigned_order_attempts from public, anon, authenticated;

create function private.sala_submit_order_attempt(
  p_request uuid, p_session_id uuid, p_revision bigint, p_items jsonb, p_notes text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor uuid := (select auth.uid());
  fingerprint bytea;
  attempt private.sala_assigned_order_attempts%rowtype;
begin
  if actor is null
    or not public.staff_has_operation_access('waiter', 'view_tables')
    or not public.staff_has_operation_access('waiter', 'create_order') then
    raise exception 'Sala operation denied' using errcode = '42501';
  end if;
  if p_request is null then
    raise exception 'Request reference required' using errcode = '22023';
  end if;

  fingerprint := pg_catalog.sha256(pg_catalog.convert_to(
    pg_catalog.jsonb_build_array(p_session_id, p_revision, p_items, p_notes)::text,
    'UTF8'
  ));

  -- The primary key serializes requests from the same operator for the same attempt.
  insert into private.sala_assigned_order_attempts (actor_id, request_id, fingerprint)
  values (actor, p_request, fingerprint)
  on conflict (actor_id, request_id) do nothing;

  select a.* into strict attempt
  from private.sala_assigned_order_attempts a
  where a.actor_id = actor and a.request_id = p_request
  for update;

  if attempt.fingerprint <> fingerprint then
    raise exception 'Request reference already used for a different order' using errcode = '22023';
  end if;

  if attempt.order_id is null and attempt.error_code is null then
    begin
      attempt.order_id := private.sala_send_assigned_order(p_session_id, p_revision, p_items, p_notes);
    exception
      when sqlstate '22023' or sqlstate '22P02' or sqlstate '40001'
        or sqlstate '42501' or sqlstate 'P0001' then
        -- The inner block rolls back the rejected order before recording its outcome.
        attempt.error_code := sqlstate;
    end;

    update private.sala_assigned_order_attempts a
    set order_id = attempt.order_id, error_code = attempt.error_code
    where a.actor_id = actor and a.request_id = p_request;
  end if;

  return jsonb_strip_nulls(jsonb_build_object('order_id', attempt.order_id, 'error_code', attempt.error_code));
end;
$$;

create function private.sala_get_order_attempt(p_request uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor uuid := (select auth.uid());
  outcome jsonb;
begin
  if actor is null
    or not public.staff_has_operation_access('waiter', 'view_tables')
    or not public.staff_has_operation_access('waiter', 'create_order') then
    raise exception 'Sala operation denied' using errcode = '42501';
  end if;
  select jsonb_strip_nulls(jsonb_build_object('order_id', a.order_id, 'error_code', a.error_code))
  into outcome
  from private.sala_assigned_order_attempts a
  where a.actor_id = actor and a.request_id = p_request;
  return outcome;
end;
$$;

create function public.sala_submit_order_attempt(
  p_request uuid, p_session_id uuid, p_revision bigint, p_items jsonb, p_notes text
)
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select private.sala_submit_order_attempt(p_request, p_session_id, p_revision, p_items, p_notes);
$$;

create function public.sala_get_order_attempt(p_request uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select private.sala_get_order_attempt(p_request);
$$;

revoke execute on function private.sala_submit_order_attempt(uuid,uuid,bigint,jsonb,text) from public, anon;
revoke execute on function private.sala_get_order_attempt(uuid) from public, anon;
revoke execute on function public.sala_submit_order_attempt(uuid,uuid,bigint,jsonb,text) from public, anon;
revoke execute on function public.sala_get_order_attempt(uuid) from public, anon;
grant execute on function private.sala_submit_order_attempt(uuid,uuid,bigint,jsonb,text) to authenticated;
grant execute on function private.sala_get_order_attempt(uuid) to authenticated;
grant execute on function public.sala_submit_order_attempt(uuid,uuid,bigint,jsonb,text) to authenticated;
grant execute on function public.sala_get_order_attempt(uuid) to authenticated;
