CREATE OR REPLACE FUNCTION private.hw56_validate_void(p_session uuid, p_item uuid, p_revision bigint, p_expected_remaining bigint, p_department_revision bigint, p_qty integer, p_reason text, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; o public.orders; i public.order_items;
 d private.hw53_department_progress; v_qty bigint; v_amount numeric; bill jsonb; quote jsonb; historical_unit numeric; projected private.hw56_session_projection;
begin
 if auth.uid() is null or not coalesce(public.staff_has_operation_access('waiter','view_tables'),false)
 or not coalesce(public.staff_has_operation_access('waiter','edit_order'),false)
 then raise exception 'Permission denied' using errcode='42501';end if;
 if p_session is null or p_item is null or p_revision is null or p_expected_remaining is null
 or p_department_revision is null or p_qty is null or p_qty<=0
 or p_reason is null or p_reason not in ('customer_changed_mind','order_error','unavailable','preparation_error','other')
 or char_length(coalesce(p_note,''))>500 or (p_reason='other' and nullif(btrim(p_note),'') is null)
 then raise exception 'Invalid void request' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where id=p_session for update;
 if not found or s.closed_at is not null then raise exception 'Session unavailable' using errcode='22023';end if;
 if s.revision is distinct from p_revision then raise exception 'Session changed; refresh' using errcode='40001';end if;
 perform private.hw53_assert_unfrozen(p_session);
 perform private.hw53_assert_no_roman_plan(p_session);
 if exists(select 1 from public.sala_payments where session_id=p_session)
 then raise exception 'Payment recorded: accounting adjustment required' using errcode='22023';end if;
 select ord.* into o from public.orders ord join public.sala_session_orders so on so.order_id=ord.id
 join public.order_items oi on oi.order_id=ord.id where so.session_id=p_session and oi.id=p_item for update of ord;
 if not found or o.order_type<>'dine_in' or o.payment_status<>'unpaid'
 or o.status not in ('received','accepted','preparing')
 then raise exception 'Order unavailable for rapid void' using errcode='22023';end if;
 select * into i from public.order_items where id=p_item and order_id=o.id for update;
 if not found then raise exception 'Item unavailable' using errcode='22023';end if;
 if not exists(select 1 from public.sala_item_assignments where order_item_id=p_item and session_id=p_session)
 then raise exception 'Item assignment missing' using errcode='22023';end if;
 select dp.* into d from private.hw53_department_progress dp join private.hw53_item_departments x
 on x.order_id=dp.order_id and x.department=dp.department
 where x.order_item_id=p_item and x.order_id=o.id for update of dp;
 if not found or d.status not in ('received','accepted','preparing')
 then raise exception 'Department unavailable or ready: manager review required' using errcode='22023';end if;
 if exists(select 1 from private.hw53_item_secondary_departments x
  left join private.hw53_department_progress dp on dp.order_id=o.id and dp.department=x.department
  where x.order_item_id=p_item and (dp.status is null or dp.status not in ('received','accepted','preparing')))
 then raise exception 'Department unavailable or ready: manager review required' using errcode='22023';end if;
 if d.revision is distinct from p_department_revision then raise exception 'Department changed; refresh' using errcode='40001';end if;
 select coalesce(sum(quantity),0),coalesce(sum(quantity*unit_price),0) into v_qty,v_amount
 from private.hw56_item_voids where order_item_id=p_item;
 historical_unit:=private.hw56_historical_unit(i.unit_price,i.selected_options,i.quantity,i.line_total);
 if v_amount is distinct from v_qty*historical_unit then raise exception 'Historical void amount mismatch' using errcode='22023';end if;
 if i.quantity-v_qty is distinct from p_expected_remaining then raise exception 'Item quantity changed; refresh' using errcode='40001';end if;
 bill:=private.sala_payment_summary(p_session);
 if not coalesce(not (bill->>'reconciliation_required')::boolean,false)
 or (bill->>'paid_cents')::bigint is distinct from 0::bigint
 then raise exception 'Bill reconciliation required' using errcode='22023';end if;
 select * into projected from private.hw56_session_projection where session_id=s.id;
 if not found or projected.projection_mismatch then raise exception 'Effective bill reconciliation required' using errcode='22023';end if;
 quote:=private.hw56_void_amount(i.quantity,historical_unit,i.line_total,v_qty,p_qty);
 return quote||jsonb_build_object('session_id',s.id,'order_id',o.id,'item_id',i.id,
 'department',d.department,'session_revision',s.revision,'department_revision',d.revision,
 'bill_total_cents',projected.projected_total_cents,'reason',p_reason,'reason_note',nullif(btrim(p_note),''));
end $function$
;
CREATE OR REPLACE FUNCTION private.hw_sala_ready_to_serve()
 RETURNS TABLE(order_id uuid, order_number text, table_number text, department text, revision bigint, ready_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
$function$
;
CREATE OR REPLACE FUNCTION private.hw_sala_confirm_served(p_order uuid, p_department text, p_revision bigint)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
$function$
;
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
 'department',d.department,'department_revision',d.revision,'department_status',d.department_status))
 from public.sala_item_assignments a join public.sala_table_sessions s on s.id=a.session_id and s.closed_at is null
 join private.hw56_effective_items i on i.id=a.order_item_id join public.orders o on o.id=i.order_id
 join public.sala_session_orders so on so.order_id=o.id and so.session_id=s.id
 left join private.hw56_effective_department_lines d on d.order_item_id=i.id and d.session_id=s.id
 where o.order_type='dine_in' and o.status<>'cancelled'),'[]'::jsonb)
 ) into result;
 return result;
end $function$
;
DROP FUNCTION public.hw_sala_void_line(uuid,uuid,bigint,bigint,integer,text,text,uuid,jsonb);
-- Keep department notice access until the last recorded void is acknowledged.
