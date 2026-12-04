-- Actual preview database only: szteaeceblbxplnpnrpt (child of staging).
-- Notice read/acknowledgement only. Do not expose void creation.
create function private.hw56_notice_list_api(p_department text)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
begin
 if auth.uid() is null or not private.hw53_department_allowed(p_department,'view_orders') then raise exception 'Department not authorized' using errcode='42501';end if;
 return private.hw56_department_void_notices(p_department);
end $fn$;
create function private.hw56_notice_ack_api(p_request uuid,p_department text)
returns jsonb language plpgsql security definer set search_path='' as $fn$
begin
 if auth.uid() is null or not private.hw53_department_allowed(p_department,'view_orders') or not private.hw53_department_allowed(p_department,'update_order_status') then raise exception 'Department not authorized' using errcode='42501';end if;
 return private.hw56_ack_void_notice(p_request,p_department);
end $fn$;
revoke all on function private.hw56_notice_list_api(text),private.hw56_notice_ack_api(uuid,text) from public,anon,authenticated,service_role;
grant execute on function private.hw56_notice_list_api(text),private.hw56_notice_ack_api(uuid,text) to authenticated;
create function public.hw56_department_void_notices(p_department text) returns jsonb language sql stable security invoker set search_path='' as $fn$ select private.hw56_notice_list_api(p_department) $fn$;
create function public.hw56_ack_void_notice(p_request uuid,p_department text) returns jsonb language sql security invoker set search_path='' as $fn$ select private.hw56_notice_ack_api(p_request,p_department) $fn$;
revoke all on function public.hw56_department_void_notices(text),public.hw56_ack_void_notice(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.hw56_department_void_notices(text),public.hw56_ack_void_notice(uuid,text) to authenticated;
