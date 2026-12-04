-- Actual staging child only. Eligibility is a UI hint; mutation API independently validates.
CREATE OR REPLACE FUNCTION private.hw56_sala_snapshot()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare result jsonb;
begin
 if auth.uid() is null or not coalesce(public.staff_has_operation_access('waiter','view_tables'),false)
 then raise exception 'Sala operation not authorized' using errcode='42501';end if;
 select jsonb_build_object(
 'sessions',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'table_number',s.table_number,'covers',s.covers,'responsible_id',s.responsible_id,'revision',s.revision,'opened_at',s.opened_at)) from public.sala_table_sessions s where s.closed_at is null),'[]'::jsonb),
 'orders',coalesce((select jsonb_agg(jsonb_build_object('id',o.id,'order_number',o.order_number,'table_number',o.table_number,'status',o.status,'payment_status',o.payment_status,'total',o.total-coalesce(v.amount,0),'original_total',o.total,'assigned_waiter',o.assigned_waiter,'created_at',o.created_at) order by o.created_at desc,o.id)
 from public.orders o left join lateral(select sum(l.quantity*l.unit_price) amount from private.hw56_item_voids l join public.order_items i on i.id=l.order_item_id where i.order_id=o.id) v on true
 where o.order_type='dine_in' and o.status not in ('completed','cancelled')),'[]'::jsonb),
 'assignments',coalesce((select jsonb_agg(jsonb_build_object('session_id',a.session_id,'person_number',a.person_number,'shared_people',a.shared_people,'revision',a.revision,'order_item_id',a.order_item_id,
 'order_items',jsonb_build_object('id',i.id,'product_name',i.product_name,'quantity',i.effective_quantity,'line_total',i.effective_line_total,'order_id',i.order_id,'original_quantity',i.quantity,'voided_quantity',i.voided_quantity,'original_line_total',i.line_total,'selected_options',i.selected_options,'notes',i.notes,
 'orders',jsonb_build_object('status',o.status,'payment_status',o.payment_status)),
 'department',d.department,'department_revision',d.revision,'department_status',d.department_status,
 'void_eligible',coalesce(s.session_kind='table' and i.effective_quantity between 1 and 99
 and o.assigned_waiter is not null and o.customer_id is null and o.payment_status='unpaid'
 and o.status in ('received','accepted','preparing') and d.department_status in ('received','accepted','preparing')
 and not exists(select 1 from private.hw53_dine_requests r where r.order_id=o.id or (r.session_id=s.id and r.status='pending'))
 and not exists(select 1 from public.sala_payments p where p.session_id=s.id)
 and not exists(select 1 from private.hw53_checkout_reservations r where r.session_id=s.id and r.state='reserved')
 and not exists(select 1 from public.sala_roman_plans p where p.session_id=s.id and p.cancelled_at is null)
 and not exists(select 1 from private.hw56_session_projection p where p.session_id=s.id and p.projection_mismatch),false)))
 from public.sala_item_assignments a join public.sala_table_sessions s on s.id=a.session_id and s.closed_at is null
 join private.hw56_effective_items i on i.id=a.order_item_id join public.orders o on o.id=i.order_id
 join public.sala_session_orders so on so.order_id=o.id and so.session_id=s.id
 left join private.hw56_effective_department_lines d on d.order_item_id=i.id and d.session_id=s.id
 where o.order_type='dine_in' and o.status<>'cancelled'),'[]'::jsonb)
 ) into result;
 return result;
end $function$
;
