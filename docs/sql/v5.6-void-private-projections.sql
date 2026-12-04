-- V5.6 phase 2: private projections; staging only.
-- No replacement of live readers, no public API, no mutation.
create view private.hw56_effective_order_totals with (security_invoker=true) as
select so.session_id,o.id as order_id,o.status,
 round(o.total*100)::bigint as recorded_order_cents,
 coalesce(sum(round(i.line_total*100)::bigint),0)::bigint as original_cents,
 coalesce(sum(round(i.effective_line_total*100)::bigint),0)::bigint as effective_cents,
 coalesce(sum(round((i.line_total-i.effective_line_total)*100)::bigint),0)::bigint as void_cents,
 count(*) filter(where i.id is not null and (i.effective_quantity<0 or i.effective_line_total<0
 or (i.voided_quantity>0 and i.effective_line_total<>i.effective_quantity*i.unit_price))) as invalid_effective_lines
from public.sala_session_orders so join public.orders o on o.id=so.order_id
left join private.hw56_effective_items i on i.order_id=o.id
where o.status<>'cancelled'
group by so.session_id,o.id,o.status,o.total;
revoke all on private.hw56_effective_order_totals from public,anon,authenticated,service_role;

create view private.hw56_effective_allocations with (security_invoker=true) as
with lines as (
 select so.session_id,i.id as order_item_id,round(i.effective_line_total*100)::bigint as cents,
 a.person_number,coalesce(a.shared_people,'{}'::integer[]) as shared,
 a.order_item_id is null as missing_assignment
 from public.sala_session_orders so join public.orders o on o.id=so.order_id
 join private.hw56_effective_items i on i.order_id=o.id
 left join public.sala_item_assignments a on a.order_item_id=i.id and a.session_id=so.session_id
 where o.status<>'cancelled'
)
select session_id,order_item_id,coalesce(person_number,0) as person,cents,missing_assignment
from lines where cardinality(shared)=0
union all
select l.session_id,l.order_item_id,x.person,
 l.cents/cardinality(l.shared)+case when x.ord<=mod(l.cents,cardinality(l.shared)) then 1 else 0 end,
 l.missing_assignment
from lines l cross join lateral unnest(l.shared) with ordinality as x(person,ord)
where cardinality(l.shared)>0;
revoke all on private.hw56_effective_allocations from public,anon,authenticated,service_role;

create view private.hw56_effective_department_lines with (security_invoker=true) as
select so.session_id,o.id as order_id,d.department,d.revision,d.status as department_status,
 i.id as order_item_id,i.product_name,i.quantity as original_quantity,
 i.voided_quantity,i.effective_quantity,i.selected_options,i.notes,
 coalesce((select jsonb_agg(jsonb_build_object('request_id',v.request_id,'quantity',v.quantity,
 'reason',v.reason,'reason_note',v.reason_note,'created_at',v.created_at) order by v.created_at,v.request_id)
 from private.hw56_item_voids v where v.order_item_id=i.id),'[]'::jsonb) as void_history
from public.sala_session_orders so join public.orders o on o.id=so.order_id
join private.hw56_effective_items i on i.order_id=o.id
join private.hw53_item_departments x on x.order_item_id=i.id and x.order_id=o.id
join private.hw53_department_progress d on d.order_id=o.id and d.department=x.department
where o.status<>'cancelled';
revoke all on private.hw56_effective_department_lines from public,anon,authenticated,service_role;

create view private.hw56_session_projection with (security_invoker=true) as
with order_totals as (
 select session_id,sum(recorded_order_cents)::bigint as recorded_cents,
 sum(original_cents)::bigint as original_cents,sum(effective_cents)::bigint as effective_cents,
 sum(void_cents)::bigint as void_cents,
 bool_or(recorded_order_cents<>original_cents or invalid_effective_lines>0) as order_mismatch
 from private.hw56_effective_order_totals group by session_id
), allocations as (
 select session_id,sum(cents)::bigint as allocated_cents,
 bool_or(missing_assignment) as missing_assignment
 from private.hw56_effective_allocations group by session_id
)
select s.id as session_id,s.revision,s.closed_at,
 coalesce(o.original_cents,0) as original_consumption_cents,
 coalesce(o.effective_cents,0) as effective_consumption_cents,
 coalesce(o.void_cents,0) as void_cents,
 coalesce(a.allocated_cents,0) as allocated_cents,
 150*coalesce(cardinality(c.people),0)::bigint as cover_cents,
 coalesce(o.effective_cents,0)+150*coalesce(cardinality(c.people),0)::bigint as projected_total_cents,
 coalesce(o.order_mismatch,false) or coalesce(a.missing_assignment,false)
 or coalesce(o.effective_cents,0)<>coalesce(a.allocated_cents,0)
 or coalesce(o.recorded_cents,0)-coalesce(o.void_cents,0)<>coalesce(o.effective_cents,0)
 as projection_mismatch
from public.sala_table_sessions s left join order_totals o on o.session_id=s.id
left join allocations a on a.session_id=s.id
left join public.sala_cover_selection c on c.session_id=s.id;
revoke all on private.hw56_session_projection from public,anon,authenticated,service_role;
-- projection_mismatch is only an additional consistency check, NOT a replacement for
-- sala_bill reconciliation checks (unlinked orders, legacy payment, legacy cover, etc.).
