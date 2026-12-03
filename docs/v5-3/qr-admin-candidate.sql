CREATE FUNCTION private.hw53_list_qrs() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE r jsonb;
BEGIN
 if auth.uid() is null or not public.is_homelywood_admin() then raise exception 'Admin required' using errcode='42501';end if;
 select coalesce(jsonb_agg(jsonb_build_object('table_number',q.table_number,'qr_key',q.qr_key,'created_at',q.created_at) order by q.table_number::integer),'[]'::jsonb) into r from private.hw53_qr_registry q;
 return r;
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_staff_resolve_qr(p_qr uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE n text;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('waiter','view_tables') then raise exception 'Sala operation denied' using errcode='42501';end if;
 select table_number into n from private.hw53_qr_registry where qr_key=p_qr;
 if not found then raise exception 'Table unavailable' using errcode='22023';end if;
 return n;
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_list_qrs() RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $fn$ select private.hw53_list_qrs() $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_list_qrs() FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_list_qrs() TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_list_qrs() FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_list_qrs() TO authenticated;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_staff_resolve_qr(p_qr uuid) RETURNS text LANGUAGE sql STABLE SET search_path TO '' AS $fn$ select private.hw53_staff_resolve_qr(p_qr) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_staff_resolve_qr(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_staff_resolve_qr(uuid) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_staff_resolve_qr(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_staff_resolve_qr(uuid) TO authenticated;
