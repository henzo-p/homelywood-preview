-- Candidate only, after department-operations-candidate.sql and waiter-multiarea-candidate.sql.
-- Existing Bar operation permission must be explicit, not area-default fallback.
WITH target AS (
 SELECT id FROM public.profiles WHERE role='waiter' AND active AND NOT coalesce(is_admin,false) AND NOT coalesce(is_manager,false)
)
INSERT INTO public.staff_area_permissions(user_id,area_key,can_access)
SELECT id,'bar',true FROM target
ON CONFLICT(user_id,area_key) DO UPDATE SET can_access=excluded.can_access,updated_at=now();
WITH target AS (
 SELECT id FROM public.profiles WHERE role='waiter' AND active AND NOT coalesce(is_admin,false) AND NOT coalesce(is_manager,false)
)
INSERT INTO public.staff_operation_permissions(user_id,area_key,operation_key,can_execute)
SELECT t.id,'bar',o.operation_key,true FROM target t CROSS JOIN (VALUES ('view_orders'),('update_order_status')) o(operation_key)
ON CONFLICT(user_id,area_key,operation_key) DO UPDATE SET can_execute=excluded.can_execute,updated_at=now();
-- Do not apply until backend/role provisioning/UI are tested together.
-- New waiter invitation endpoint and Admin preset still require adding Bar safely.
-- Bank quick-sale permissions are intentionally not granted by this script.
