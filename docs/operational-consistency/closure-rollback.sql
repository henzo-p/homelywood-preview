CREATE OR REPLACE FUNCTION private.sala_close_table(p_session uuid, p_revision bigint)
 RETURNS sala_table_sessions
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; b jsonb;
begin
if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','close_cash') then raise exception 'Permission denied' using errcode='42501';end if;
select * into s from public.sala_table_sessions where id=p_session for update;
if s.id is null then raise exception 'Session unavailable';end if;
if s.closed_at is not null then return s;end if;
if s.revision is distinct from p_revision then raise exception 'Session changed' using errcode='40001';end if;
b:=private.sala_payment_summary(p_session);
if (b->>'reconciliation_required')::boolean or (b->>'remaining_cents')::bigint<>0 or (b->>'overpaid_cents')::bigint<>0 then raise exception 'Unsettled or inconsistent bill';end if;
if exists(select 1 from public.sala_transfer_requests where session_id=p_session and status='pending') then raise exception 'Pending responsibility transfer';end if;
if exists(select 1 from public.sala_session_orders so join public.orders o on o.id=so.order_id where so.session_id=p_session and o.status not in ('ready','completed','cancelled')) then raise exception 'Orders still in preparation';end if;
insert into public.sala_closure_audit(session_id,actor_id,bill_snapshot) values(p_session,auth.uid(),b);
update public.sala_table_sessions set closed_at=now(),updated_at=now(),revision=revision+1 where id=p_session returning * into s;
return s;
end $function$;
CREATE OR REPLACE FUNCTION public.staff_update_table_order_status(p_order_id uuid, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_user uuid := (select auth.uid()); v_current text;
begin
 if v_user is null or not public.staff_has_operation_access('kitchen','update_order_status') then raise exception 'Kitchen operation not authorized' using errcode='42501'; end if;
 if p_status not in ('accepted','preparing','ready','completed','cancelled') then raise exception 'Invalid status' using errcode='22023'; end if;
 select status into v_current from public.orders where id=p_order_id and order_type='dine_in' for update;
 if not found then raise exception 'Table order not found' using errcode='P0002'; end if;
 if not ((v_current='received' and p_status in ('accepted','preparing','cancelled')) or (v_current='accepted' and p_status in ('preparing','cancelled')) or (v_current='preparing' and p_status in ('ready','cancelled')) or (v_current='ready' and p_status='completed')) then raise exception 'Invalid status transition: % -> %',v_current,p_status using errcode='22023'; end if;
 update public.orders set status=p_status,updated_at=now() where id=p_order_id;
 insert into public.order_events(order_id,actor_id,event_type,details) values(p_order_id,v_user,'status_changed',jsonb_build_object('from',v_current,'to',p_status));
end; $function$;
