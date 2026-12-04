-- STAGING ONLY: preserve public wrappers, signatures and access checks.
-- No mutation grant. Ledger remains empty except in rollback-only tests.
CREATE OR REPLACE FUNCTION private.sala_bill(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; result jsonb;
begin
if auth.uid() is null or not (public.staff_has_operation_access('waiter','view_tables') or public.staff_has_operation_access('cash','view_orders')) then raise exception 'Permission denied' using errcode='42501';end if;
select * into s from public.sala_table_sessions where id=p_session;
if s.id is null then raise exception 'Session unavailable';end if;
with linked as (
 select o.id,o.total,o.payment_status,o.cover_charge from public.sala_session_orders so join public.orders o on o.id=so.order_id where so.session_id=s.id and o.status<>'cancelled'
), lines as (
 select i.id,round(i.effective_line_total*100)::bigint cents,a.person_number,coalesce(a.shared_people,'{}'::integer[]) shared
 from linked l join private.hw56_effective_items i on i.order_id=l.id left join public.sala_item_assignments a on a.order_item_id=i.id and a.session_id=s.id
), allocation as (
 select coalesce(person_number,0) person,cents from lines where cardinality(shared)=0
 union all
 select x.person, (l.cents/cardinality(l.shared)) + case when x.ord<=mod(l.cents,cardinality(l.shared)) then 1 else 0 end from lines l cross join lateral unnest(l.shared) with ordinality as x(person,ord) where cardinality(l.shared)>0
), cover as (
 select coalesce((select people from public.sala_cover_selection where session_id=s.id),'{}'::integer[]) people
), person_totals as (
 select n person,coalesce((select sum(a.cents) from allocation a where a.person=n),0)::bigint consumption_cents,case when n=any(c.people) then 150 else 0 end cover_cents
 from generate_series(0,s.covers) n cross join cover c
), totals as (
 select coalesce(sum(consumption_cents),0)::bigint consumption_cents,coalesce(sum(cover_cents),0)::bigint cover_cents,jsonb_agg(jsonb_build_object('person',person,'consumption_cents',consumption_cents,'cover_cents',cover_cents,'total_cents',consumption_cents+cover_cents) order by person) people from person_totals
), issues as (
 select
 (select count(*) from public.orders o where o.order_type='dine_in' and o.table_number=s.table_number and o.status not in ('cancelled','completed') and not exists(select 1 from public.sala_session_orders so where so.order_id=o.id)) unlinked_orders,
 (select count(*) from lines where person_number is null) missing_assignments,
 (select count(*) from linked where payment_status is distinct from 'unpaid') legacy_payment_orders,
 (select count(*) from linked where cover_charge<>0) legacy_cover_orders,
 (select coalesce(sum(round(total*100)::bigint),0) from linked) - coalesce((select sum(void_cents) from private.hw56_effective_order_totals where session_id=s.id),0) order_cents,
 coalesce((select projection_mismatch from private.hw56_session_projection where session_id=s.id),true) projection_mismatch
)
select jsonb_build_object('session_id',s.id,'table_number',s.table_number,'session_revision',s.revision,'closed_at',s.closed_at,'person_count',s.covers,'cover_revision',coalesce((select revision from public.sala_cover_selection where session_id=s.id),0),'people',t.people,'consumption_cents',t.consumption_cents,'cover_cents',t.cover_cents,'total_cents',t.consumption_cents+t.cover_cents,'unlinked_orders',i.unlinked_orders,'missing_assignments',i.missing_assignments,'legacy_payment_orders',i.legacy_payment_orders,'legacy_cover_orders',i.legacy_cover_orders,'order_total_mismatch',i.order_cents<>t.consumption_cents or i.projection_mismatch,'reconciliation_required',i.unlinked_orders>0 or i.missing_assignments>0 or i.legacy_payment_orders>0 or i.legacy_cover_orders>0 or i.order_cents<>t.consumption_cents or i.projection_mismatch,'payment_enabled',false) into result from totals t cross join issues i;
return result;
end $function$
;

CREATE OR REPLACE FUNCTION private.hw53_cash_detail(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE b jsonb; lines jsonb; line_cents bigint;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') then raise exception 'Permission denied' using errcode='42501';end if;
 b:=private.sala_payment_summary(p_session);
 SELECT coalesce(jsonb_agg(jsonb_build_object(
 'order_number',o.order_number,'product_name',i.product_name,'bacco_code',p.bacco_code,
 'quantity',i.effective_quantity,'base_cents',round(i.unit_price*100)::bigint,'line_cents',round(i.effective_line_total*100)::bigint,
 'item_id',i.id,'original_quantity',i.quantity,'voided_quantity',i.voided_quantity,'original_line_cents',round(i.line_total*100)::bigint,
 'options',i.selected_options,'notes',i.notes,'person',a.person_number,'shared_people',a.shared_people
 ) ORDER BY o.order_number,i.created_at,i.id),'[]'::jsonb),coalesce(sum(round(i.effective_line_total*100)::bigint),0)
 INTO lines,line_cents
 FROM public.sala_session_orders so JOIN public.orders o ON o.id=so.order_id
 JOIN private.hw56_effective_items i ON i.order_id=o.id LEFT JOIN public.products p ON p.id=i.product_id
 LEFT JOIN public.sala_item_assignments a ON a.order_item_id=i.id AND a.session_id=so.session_id
 WHERE so.session_id=p_session AND o.status<>'cancelled';
 RETURN jsonb_build_object('bill',b,'lines',lines,'lines_match',line_cents=(b->>'consumption_cents')::bigint,'code_notice','Current catalog codes; not historical code snapshots');
END $function$
;

CREATE OR REPLACE FUNCTION private.hw53_department_queue(p_department text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
 IF NOT private.hw53_department_allowed(p_department,'view_orders') THEN RAISE EXCEPTION 'Department not authorized' USING errcode='42501'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object(
 'id',o.id,'order_number',o.order_number,'table_number',o.table_number,'order_type',o.order_type,
 'status',d.status,'revision',d.revision,'created_at',o.created_at,'notes',o.notes,
 'items',(SELECT jsonb_agg(jsonb_build_object('product_name',i.product_name,'quantity',i.effective_quantity,'selected_options',i.selected_options,'notes',i.notes,
 'item_id',i.id,'original_quantity',i.quantity,'voided_quantity',i.voided_quantity,
 'void_history',coalesce((select dl.void_history from private.hw56_effective_department_lines dl where dl.order_item_id=i.id and dl.department=p_department),'[]'::jsonb)) ORDER BY i.created_at,i.id)
 FROM private.hw53_item_departments x JOIN private.hw56_effective_items i ON i.id=x.order_item_id
 WHERE x.order_id=o.id AND x.department=p_department)
 ) ORDER BY o.created_at DESC,o.id),'[]'::jsonb) INTO result
 FROM private.hw53_department_progress d JOIN public.orders o ON o.id=d.order_id
 JOIN public.sala_session_orders so ON so.order_id=o.id JOIN public.sala_table_sessions s ON s.id=so.session_id
 WHERE d.department=p_department AND o.order_type='dine_in' AND o.status IN ('received','accepted','preparing','ready') AND s.closed_at IS NULL;
 RETURN result;
END $function$
;
