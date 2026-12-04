begin;
CREATE OR REPLACE FUNCTION private.hw53_snapshot_department()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE o public.orders; category_code integer; dest text;
BEGIN
 SELECT * INTO o FROM public.orders WHERE id=NEW.order_id;
 IF o.order_type IS DISTINCT FROM 'dine_in' THEN RETURN NEW; END IF;
 IF o.status IS DISTINCT FROM 'received' OR NOT EXISTS(
  SELECT 1 FROM public.sala_session_orders so JOIN public.sala_table_sessions s ON s.id=so.session_id
  WHERE so.order_id=NEW.order_id AND s.closed_at IS NULL
 ) THEN RAISE EXCEPTION 'Routing requires new order in open table session' USING errcode='22023'; END IF;
 IF NEW.quick_kind IS NOT NULL THEN
  category_code:=CASE NEW.quick_kind WHEN 'shot' THEN 2000 WHEN 'drink' THEN 1950 WHEN 'beer' THEN 1600 END;
  dest:=private.hw53_department_for_group(category_code);
 ELSE
  SELECT c.bacco_code,coalesce(t.department,private.hw53_department_for_group(c.bacco_code))
  INTO category_code,dest
  FROM public.products p JOIN public.categories c ON c.id=p.category_id
  LEFT JOIN hw_catalog_candidate.category_text t ON t.category_id=c.id
  WHERE p.id=NEW.product_id;
 END IF;
 IF dest IS NULL THEN RAISE EXCEPTION 'Product department missing: review catalog' USING errcode='22023'; END IF;
 INSERT INTO private.hw53_item_departments(order_item_id,order_id,category_code,department)
 VALUES(NEW.id,NEW.order_id,category_code,dest);
 INSERT INTO private.hw53_department_progress(order_id,department) VALUES(NEW.order_id,dest)
 ON CONFLICT(order_id,department) DO NOTHING;
 RETURN NEW;
END $function$;
revoke all on function private.hw53_snapshot_department() from public,anon,authenticated,service_role;
commit;