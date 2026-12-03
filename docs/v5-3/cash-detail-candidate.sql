CREATE FUNCTION private.hw53_cash_detail(p_session uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE b jsonb; lines jsonb; line_cents bigint;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') then raise exception 'Permission denied' using errcode='42501';end if;
 b:=private.sala_payment_summary(p_session);
 SELECT coalesce(jsonb_agg(jsonb_build_object(
 'order_number',o.order_number,'product_name',i.product_name,'bacco_code',p.bacco_code,
 'quantity',i.quantity,'base_cents',round(i.unit_price*100)::bigint,'line_cents',round(i.line_total*100)::bigint,
 'options',i.selected_options,'notes',i.notes,'person',a.person_number,'shared_people',a.shared_people
 ) ORDER BY o.order_number,i.created_at,i.id),'[]'::jsonb),coalesce(sum(round(i.line_total*100)::bigint),0)
 INTO lines,line_cents
 FROM public.sala_session_orders so JOIN public.orders o ON o.id=so.order_id
 JOIN public.order_items i ON i.order_id=o.id LEFT JOIN public.products p ON p.id=i.product_id
 LEFT JOIN public.sala_item_assignments a ON a.order_item_id=i.id AND a.session_id=so.session_id
 WHERE so.session_id=p_session AND o.status<>'cancelled';
 RETURN jsonb_build_object('bill',b,'lines',lines,'lines_match',line_cents=(b->>'consumption_cents')::bigint,'code_notice','Current catalog codes; not historical code snapshots');
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_cash_detail(p_session uuid) RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $fn$ select private.hw53_cash_detail(p_session) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_cash_detail(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_cash_detail(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_cash_detail(uuid) TO authenticated;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_cash_detail(uuid) TO authenticated;
