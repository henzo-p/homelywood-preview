-- DESIGN CANDIDATE ONLY. Not standalone deployable: requires department status RPC,
-- permissions, updated Kitchen/Bar UI, complete regression, and approved beverage catalog.
-- Apply in one transaction at controlled cutover; no active dine-in orders may remain.
-- Historical closed orders intentionally not backfilled.
DO $guard$
BEGIN
 IF EXISTS(SELECT 1 FROM public.orders WHERE order_type='dine_in' AND status IN ('received','accepted','preparing','ready')) THEN
  RAISE EXCEPTION 'Department routing requires drained dine-in queue';
 END IF;
END $guard$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_department_for_group(p_code integer) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
 SELECT CASE
 WHEN p_code IN (1400,1500,1600,1700,1800,1900,1950,2000,2050,2100,2900) THEN 'bar'
 WHEN p_code IN (2200,9030,9031,9032,9033,9034,9035,2300,2500,2800,9036,3100) THEN 'kitchen'
 ELSE NULL END
$fn$;
-- HW53 STATEMENT --
CREATE TABLE private.hw53_item_departments (
 order_item_id uuid PRIMARY KEY REFERENCES public.order_items(id),
 order_id uuid NOT NULL REFERENCES public.orders(id),
 category_code integer NOT NULL,
 department text NOT NULL CHECK(department IN ('bar','kitchen')),
 created_at timestamptz NOT NULL DEFAULT now()
);
-- HW53 STATEMENT --
CREATE INDEX hw53_item_departments_order ON private.hw53_item_departments(order_id,department);
-- HW53 STATEMENT --
CREATE TABLE private.hw53_department_progress (
 order_id uuid NOT NULL REFERENCES public.orders(id),
 department text NOT NULL CHECK(department IN ('bar','kitchen')),
 status text NOT NULL DEFAULT 'received' CHECK(status IN ('received','accepted','preparing','ready')),
 revision bigint NOT NULL DEFAULT 0,
 actor_id uuid REFERENCES public.profiles(id),
 updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(order_id,department)
);
-- HW53 STATEMENT --
ALTER TABLE private.hw53_item_departments ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.hw53_department_progress ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.hw53_item_departments,private.hw53_department_progress FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.hw53_department_for_group(integer) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_snapshot_department() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE o public.orders; category_code integer; dest text;
BEGIN
 SELECT * INTO o FROM public.orders WHERE id=NEW.order_id;
 IF o.order_type IS DISTINCT FROM 'dine_in' THEN RETURN NEW; END IF;
 IF o.status IS DISTINCT FROM 'received' OR NOT EXISTS(
  SELECT 1 FROM public.sala_session_orders so JOIN public.sala_table_sessions s ON s.id=so.session_id
  WHERE so.order_id=NEW.order_id AND s.closed_at IS NULL
 ) THEN RAISE EXCEPTION 'Routing requires new order in open table session' USING errcode='22023'; END IF;
 SELECT c.bacco_code INTO category_code FROM public.products p JOIN public.categories c ON c.id=p.category_id WHERE p.id=NEW.product_id;
 dest:=private.hw53_department_for_group(category_code);
 IF dest IS NULL THEN RAISE EXCEPTION 'Product department missing: review catalog' USING errcode='22023'; END IF;
 INSERT INTO private.hw53_item_departments(order_item_id,order_id,category_code,department)
 VALUES(NEW.id,NEW.order_id,category_code,dest);
 INSERT INTO private.hw53_department_progress(order_id,department) VALUES(NEW.order_id,dest)
 ON CONFLICT(order_id,department) DO NOTHING;
 RETURN NEW;
END $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_snapshot_department() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER hw53_snapshot_department AFTER INSERT ON public.order_items
FOR EACH ROW EXECUTE FUNCTION private.hw53_snapshot_department();
-- HW53 STATEMENT --
-- Compute overall preparation state from the least advanced relevant department.
-- Completed/cancelled remain order-level terminal states, governed by existing accounting guards.
CREATE FUNCTION private.hw53_aggregate_department_state(p_states text[]) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
 SELECT CASE
 WHEN coalesce(cardinality(p_states),0)=0 OR EXISTS(SELECT 1 FROM unnest(p_states) s WHERE s IS NULL OR s NOT IN ('received','accepted','preparing','ready')) THEN NULL
 WHEN 'received'=ANY(p_states) THEN 'received'
 WHEN 'accepted'=ANY(p_states) THEN 'accepted'
 WHEN 'preparing'=ANY(p_states) THEN 'preparing'
 ELSE 'ready' END
$fn$;
REVOKE ALL ON FUNCTION private.hw53_aggregate_department_state(text[]) FROM PUBLIC,anon,authenticated,service_role;
-- IMPORTANT: existing staff_update_table_order_status still updates the entire order.
-- Do not apply this foundation until it is replaced by a department-aware guarded path.
