create table public.sala_roman_plans(
 id uuid primary key default gen_random_uuid(),
 session_id uuid not null unique references public.sala_table_sessions(id),
 total_cents bigint not null check(total_cents>0),
 paid_before_cents bigint not null check(paid_before_cents>=0),
 created_by uuid not null references public.profiles(id),
 created_at timestamptz not null default now()
);
create table public.sala_roman_shares(
 plan_id uuid not null references public.sala_roman_plans(id),
 person_number integer not null check(person_number between 1 and 60),
 amount_cents bigint not null check(amount_cents>0),
 payment_id uuid unique references public.sala_payments(id),
 primary key(plan_id,person_number)
);
alter table public.sala_roman_plans enable row level security;
alter table public.sala_roman_shares enable row level security;
revoke all on public.sala_roman_plans,public.sala_roman_shares from public,anon,authenticated;
grant select on public.sala_roman_plans,public.sala_roman_shares to authenticated;
create policy roman_plan_read on public.sala_roman_plans for select to authenticated using(public.staff_has_operation_access('cash','view_orders') or public.staff_has_operation_access('waiter','view_tables'));
create policy roman_share_read on public.sala_roman_shares for select to authenticated using(public.staff_has_operation_access('cash','view_orders') or public.staff_has_operation_access('waiter','view_tables'));
create function private.sala_create_roman_plan(p_session uuid,p_people integer[],p_expected_total bigint,p_expected_paid bigint) returns uuid language plpgsql security definer set search_path='' as $$
declare s public.sala_table_sessions; b jsonb; people integer[]; n integer; amount bigint; pid uuid;
begin
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
 select * into s from public.sala_table_sessions where id=p_session and closed_at is null for update;
 if s.id is null then raise exception 'Session unavailable';end if;
 b:=private.sala_payment_summary(p_session);
 if not coalesce((b->>'payment_enabled')::boolean,false) then raise exception 'Payment disabled';end if;
 if (b->>'total_cents')::bigint is distinct from p_expected_total or (b->>'paid_cents')::bigint is distinct from p_expected_paid then raise exception 'Bill changed' using errcode='40001';end if;
 select array_agg(distinct x order by x) into people from unnest(p_people) x;
 n:=coalesce(cardinality(people),0);amount:=(b->>'remaining_cents')::bigint;
 if n<2 or n>60 or amount<n or exists(select 1 from unnest(people) x where x is null or x<1 or x>s.covers) then raise exception 'Invalid participants';end if;
 insert into public.sala_roman_plans(session_id,total_cents,paid_before_cents,created_by) values(p_session,amount,p_expected_paid,auth.uid()) returning id into pid;
 insert into public.sala_roman_shares(plan_id,person_number,amount_cents) select pid,x,amount/n+case when ord<=mod(amount,n) then 1 else 0 end from unnest(people) with ordinality t(x,ord);
 return pid;
end $$;
create function private.sala_pay_roman_share(p_plan uuid,p_person integer,p_request uuid,p_method text) returns public.sala_payments language plpgsql security definer set search_path='' as $$
declare plan public.sala_roman_plans; share public.sala_roman_shares; s public.sala_table_sessions; b jsonb; r public.sala_payments; expected bigint;
begin
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
 select * into plan from public.sala_roman_plans where id=p_plan;
 select * into s from public.sala_table_sessions where id=plan.session_id for update;
 if s.id is null then raise exception 'Plan unavailable';end if;
 select * into share from public.sala_roman_shares where plan_id=p_plan and person_number=p_person for update;
 if share.plan_id is null then raise exception 'Share unavailable';end if;
 if share.payment_id is not null then
 select * into r from public.sala_payments where id=share.payment_id;
 if r.request_id=p_request and r.method=p_method and r.actor_id=auth.uid() then return r;end if;
 raise exception 'Share already paid';end if;
 b:=private.sala_payment_summary(s.id);
 select plan.paid_before_cents+coalesce(sum(amount_cents) filter(where payment_id is not null),0) into expected from public.sala_roman_shares where plan_id=p_plan;
 if (b->>'paid_cents')::bigint<>expected or (b->>'total_cents')::bigint<>plan.total_cents+plan.paid_before_cents then raise exception 'Roman plan no longer matches bill' using errcode='40001';end if;
 select * into r from private.sala_register_allocated_payment(s.id,p_request,share.amount_cents,p_method,(b->>'total_cents')::bigint,expected,null);
 if exists(select 1 from public.sala_roman_shares where payment_id=r.id) then raise exception 'Payment already allocated';end if;
 update public.sala_roman_shares set payment_id=r.id where plan_id=p_plan and person_number=p_person;
 return r;
end $$;
revoke all on function private.sala_create_roman_plan(uuid,integer[],bigint,bigint),private.sala_pay_roman_share(uuid,integer,uuid,text) from public,anon,authenticated;
grant execute on function private.sala_create_roman_plan(uuid,integer[],bigint,bigint),private.sala_pay_roman_share(uuid,integer,uuid,text) to authenticated;
create function public.sala_create_roman_plan(p_session uuid,p_people integer[],p_expected_total bigint,p_expected_paid bigint) returns uuid language sql security invoker set search_path='' as $$select private.sala_create_roman_plan(p_session,p_people,p_expected_total,p_expected_paid)$$;
create function public.sala_pay_roman_share(p_plan uuid,p_person integer,p_request uuid,p_method text) returns public.sala_payments language sql security invoker set search_path='' as $$select private.sala_pay_roman_share(p_plan,p_person,p_request,p_method)$$;
revoke all on function public.sala_create_roman_plan(uuid,integer[],bigint,bigint),public.sala_pay_roman_share(uuid,integer,uuid,text) from public,anon,authenticated;
grant execute on function public.sala_create_roman_plan(uuid,integer[],bigint,bigint),public.sala_pay_roman_share(uuid,integer,uuid,text) to authenticated;