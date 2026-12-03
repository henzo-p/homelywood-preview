-- Candidate only. Execute transactionally at coordinated V5.3 release, after snapshot of permission tables.
-- Exclude privileged profiles; leave inactive accounts unchanged. No Bar grant until area exists.
-- Explicitly deny unrelated operations in the known operational areas.
WITH target AS (
 SELECT id FROM public.profiles WHERE role='waiter' AND active AND NOT coalesce(is_admin,false) AND NOT coalesce(is_manager,false)
), area_policy(area_key,can_access) AS (
 VALUES ('waiter',true),('cash',true),('kitchen',true),('management',false),('delivery',false),('community',false)
)
INSERT INTO public.staff_area_permissions(user_id,area_key,can_access)
SELECT t.id,a.area_key,a.can_access FROM target t CROSS JOIN area_policy a
ON CONFLICT(user_id,area_key) DO UPDATE SET can_access=excluded.can_access,updated_at=now();

WITH target AS (
 SELECT id FROM public.profiles WHERE role='waiter' AND active AND NOT coalesce(is_admin,false) AND NOT coalesce(is_manager,false)
), op_policy(area_key,operation_key,can_execute) AS (
 VALUES
 ('waiter','view_tables',true),('waiter','create_order',true),('waiter','edit_order',true),
 ('waiter','cancel_order',false),('waiter','manage_reservations',false),
 ('cash','view_orders',true),('cash','register_payment',true),('cash','close_cash',true),('cash','issue_refund',false),
 ('kitchen','view_orders',true),('kitchen','acknowledge_orders',false),('kitchen','update_order_status',false),('kitchen','manage_stock',false),
 ('management','view_dashboard',false),('management','manage_staff',false),('management','manage_settings',false),('management','view_reports',false),
 ('delivery','view_deliveries',false),('delivery','assign_delivery',false),('delivery','update_delivery_status',false),
 ('community','view_customers',false),('community','manage_customer_profiles',false),('community','manage_promotions',false)
)
INSERT INTO public.staff_operation_permissions(user_id,area_key,operation_key,can_execute)
SELECT t.id,p.area_key,p.operation_key,p.can_execute FROM target t CROSS JOIN op_policy p
ON CONFLICT(user_id,area_key,operation_key) DO UPDATE SET can_execute=excluded.can_execute,updated_at=now();

-- Fail closed for any pre-existing operation keys outside the approved allowlist.
UPDATE public.staff_operation_permissions o SET can_execute=false,updated_at=now()
FROM public.profiles p
WHERE p.id=o.user_id AND p.role='waiter' AND p.active AND NOT coalesce(p.is_admin,false) AND NOT coalesce(p.is_manager,false)
AND o.can_execute AND NOT (
 (o.area_key='waiter' AND o.operation_key IN ('view_tables','create_order','edit_order')) OR
 (o.area_key='cash' AND o.operation_key IN ('view_orders','register_payment','close_cash')) OR
 (o.area_key='kitchen' AND o.operation_key='view_orders')
);
