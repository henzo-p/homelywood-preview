-- Candidate only. Run after counter-account, Bar permissions and successful integrated tests.
-- Existing cash/payment permissions still mandatory; does not enable any catalog products.
WITH target AS (
 SELECT id FROM public.profiles WHERE role='waiter' AND active
 AND NOT coalesce(is_admin,false) AND NOT coalesce(is_manager,false)
)
INSERT INTO public.staff_operation_permissions(user_id,area_key,operation_key,can_execute)
SELECT id,'bar','create_counter_sale',true FROM target
ON CONFLICT(user_id,area_key,operation_key) DO UPDATE SET can_execute=excluded.can_execute,updated_at=now();
-- New staff onboarding must grant this same explicit permission when Bar is released.
-- Do not apply to production until all dependencies are tested.
