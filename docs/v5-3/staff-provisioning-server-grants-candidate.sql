-- Restore server-only privileges needed by the authenticated admin-create-staff Edge Function.
-- No grants to anonymous or authenticated browser clients.
GRANT SELECT, INSERT, UPDATE ON public.profiles,public.staff_area_permissions,public.staff_operation_permissions TO service_role;
GRANT INSERT ON public.staff_activity_logs TO service_role;
GRANT USAGE ON SEQUENCE public.staff_activity_logs_id_seq TO service_role;