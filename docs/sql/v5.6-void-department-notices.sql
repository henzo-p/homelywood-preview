-- V5.6 staging only: persistent department acknowledgement, no public API.
-- Every ledger entry is a notice; acknowledgement does not delete history.
create table private.hw56_void_acknowledgements (
 request_id uuid primary key references private.hw56_item_voids(request_id),
 actor_id uuid not null references auth.users(id),
 acknowledged_at timestamptz not null default now()
);
alter table private.hw56_void_acknowledgements enable row level security;
revoke all on private.hw56_void_acknowledgements from public,anon,authenticated,service_role;

create view private.hw56_void_notices with (security_invoker=true) as
select v.request_id,v.session_id,i.order_id,o.order_number,o.table_number,
 x.department,i.id as item_id,i.product_name,v.quantity as void_quantity,
 v.reason,v.reason_note,v.created_at,v.actor_id,
 a.actor_id as acknowledged_by,a.acknowledged_at
from private.hw56_item_voids v
join public.order_items i on i.id=v.order_item_id
join public.orders o on o.id=i.order_id
join private.hw53_item_departments x on x.order_item_id=i.id and x.order_id=o.id
left join private.hw56_void_acknowledgements a on a.request_id=v.request_id;
revoke all on private.hw56_void_notices from public,anon,authenticated,service_role;

create function private.hw56_department_void_notices(p_department text)
returns jsonb language plpgsql stable security invoker set search_path='' as $fn$
declare result jsonb;
begin
 if not private.hw53_department_allowed(p_department,'view_orders') then
 raise exception 'Department not authorized' using errcode='42501';end if;
 select coalesce(jsonb_agg(jsonb_build_object('request_id',n.request_id,'order_id',n.order_id,
 'order_number',n.order_number,'table_number',n.table_number,'item_id',n.item_id,
 'product_name',n.product_name,'void_quantity',n.void_quantity,'reason',n.reason,
 'reason_note',n.reason_note,'created_at',n.created_at) order by n.created_at,n.request_id),'[]'::jsonb)
 into result from private.hw56_void_notices n
 where n.department=p_department and n.acknowledged_at is null;
 return result;
end $fn$;
revoke all on function private.hw56_department_void_notices(text) from public,anon,authenticated,service_role;

create function private.hw56_ack_void_notice(p_request uuid,p_department text)
returns jsonb language plpgsql security invoker set search_path='' as $fn$
declare n private.hw56_void_notices; a private.hw56_void_acknowledgements;
begin
 if not private.hw53_department_allowed(p_department,'view_orders')
 or not private.hw53_department_allowed(p_department,'update_order_status') then
 raise exception 'Department operation not authorized' using errcode='42501';end if;
 select * into n from private.hw56_void_notices where request_id=p_request and department=p_department;
 if not found then raise exception 'Notice unavailable' using errcode='22023';end if;
 perform 1 from public.sala_table_sessions where id=n.session_id for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 insert into private.hw56_void_acknowledgements(request_id,actor_id) values(p_request,auth.uid())
 on conflict(request_id) do nothing;
 select * into a from private.hw56_void_acknowledgements where request_id=p_request;
 return jsonb_build_object('request_id',a.request_id,'acknowledged_by',a.actor_id,'acknowledged_at',a.acknowledged_at);
end $fn$;
revoke all on function private.hw56_ack_void_notice(uuid,text) from public,anon,authenticated,service_role;
-- Acknowledging a notice is not marking food ready or served.
-- No state changes here: full-void department completion and public UI are separate gates.
