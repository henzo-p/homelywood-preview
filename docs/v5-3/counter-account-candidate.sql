-- DESIGN CANDIDATE. Not independently deployable.
-- Apply only after catalog-parity, department-routing/operations, and waiter/Bar permissions,
-- together with updated Sala/Cash/Kitchen/Admin views and after isolated integration tests.
-- Internal order_type remains dine_in for compatibility with the approved routing/ledger.
-- session_kind is authoritative: counter accounts are never physical tables or QR targets.
ALTER TABLE public.sala_table_sessions ADD COLUMN session_kind text NOT NULL DEFAULT 'table';
ALTER TABLE public.sala_table_sessions DROP CONSTRAINT sala_table_sessions_covers_check,
 DROP CONSTRAINT sala_table_sessions_table_number_check,
 ADD CONSTRAINT hw53_session_kind_check CHECK(
 (session_kind='table' AND covers BETWEEN 1 AND 60 AND table_number ~ '^[1-9][0-9]{0,3}$') OR
 (session_kind='counter' AND covers=0 AND table_number='B-'||id::text)
 );

-- Existing V5.3 QR issuance is automatic on every session INSERT. Limit it to
-- physical tables BEFORE installing the counter QR denial trigger.
CREATE OR REPLACE FUNCTION private.hw53_open_access_trigger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 IF NEW.session_kind='table' AND NEW.closed_at IS NULL THEN
  INSERT INTO private.hw53_table_access(session_id,issued_by) VALUES(NEW.id,NEW.responsible_id) ON CONFLICT(session_id) DO NOTHING;
 END IF;
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION private.hw53_open_access_trigger() FROM PUBLIC,anon,authenticated,service_role;

CREATE TABLE private.hw53_counter_requests (
 request_id uuid PRIMARY KEY,
 session_id uuid NOT NULL UNIQUE REFERENCES public.sala_table_sessions(id),
 order_id uuid NOT NULL UNIQUE REFERENCES public.orders(id),
 actor_id uuid NOT NULL REFERENCES public.profiles(id),
 raw_items jsonb NOT NULL,
 expected_total numeric NOT NULL,
 notes text,
 created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE private.hw53_counter_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.hw53_counter_requests FROM PUBLIC,anon,authenticated,service_role;

-- Preserve account type and identity after creation.
CREATE FUNCTION private.hw53_guard_session_identity() RETURNS trigger
LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF NEW.session_kind IS DISTINCT FROM OLD.session_kind OR
 (OLD.session_kind='counter' AND (NEW.id IS DISTINCT FROM OLD.id OR NEW.table_number IS DISTINCT FROM OLD.table_number)) THEN
  RAISE EXCEPTION 'Session identity immutable' USING errcode='22023';
 END IF;
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION private.hw53_guard_session_identity() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER hw53_guard_session_identity BEFORE UPDATE ON public.sala_table_sessions
FOR EACH ROW EXECUTE FUNCTION private.hw53_guard_session_identity();

-- A quick sale has exactly one order. No later Sala order can join it.
CREATE FUNCTION private.hw53_guard_counter_link() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; o public.orders;
BEGIN
 SELECT * INTO s FROM public.sala_table_sessions WHERE id=NEW.session_id FOR UPDATE;
 IF s.session_kind='counter' THEN
  IF s.closed_at IS NOT NULL OR EXISTS(SELECT 1 FROM public.sala_session_orders WHERE session_id=s.id) THEN
   RAISE EXCEPTION 'Counter account already has its order' USING errcode='22023';
  END IF;
  SELECT * INTO o FROM public.orders WHERE id=NEW.order_id;
  IF o.table_number IS DISTINCT FROM s.table_number OR o.order_type IS DISTINCT FROM 'dine_in' OR o.cover_charge IS DISTINCT FROM 0::numeric THEN
   RAISE EXCEPTION 'Invalid counter order' USING errcode='22023';
  END IF;
 END IF;
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION private.hw53_guard_counter_link() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER hw53_guard_counter_link BEFORE INSERT ON public.sala_session_orders
FOR EACH ROW EXECUTE FUNCTION private.hw53_guard_counter_link();

-- A counter account cannot issue a customer QR access token or accept QR requests.
CREATE FUNCTION private.hw53_guard_counter_customer_access() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 IF EXISTS(SELECT 1 FROM public.sala_table_sessions WHERE id=NEW.session_id AND session_kind='counter') THEN
  RAISE EXCEPTION 'Counter account has no QR access' USING errcode='22023';
 END IF;
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION private.hw53_guard_counter_customer_access() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER hw53_counter_no_qr BEFORE INSERT OR UPDATE ON private.hw53_table_access
FOR EACH ROW EXECUTE FUNCTION private.hw53_guard_counter_customer_access();
CREATE TRIGGER hw53_counter_no_customer_request BEFORE INSERT OR UPDATE ON private.hw53_dine_requests
FOR EACH ROW EXECUTE FUNCTION private.hw53_guard_counter_customer_access();

-- A distinct operation grant is required, not the area's default permission fallback.
CREATE FUNCTION private.hw53_counter_create(p_request uuid,p_items jsonb,p_expected_total numeric,p_notes text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE sid uuid; oid uuid; iid uuid; actor uuid:=auth.uid(); existing private.hw53_counter_requests;
 q jsonb; item jsonb; total numeric; notes_clean text:=nullif(btrim(p_notes),'');
BEGIN
 IF actor IS NULL OR NOT public.staff_has_operation_access('cash','view_orders')
 OR NOT public.staff_has_operation_access('cash','register_payment')
 OR NOT public.staff_has_area_access('bar')
 OR NOT (public.is_homelywood_admin() OR EXISTS(
  SELECT 1 FROM public.staff_operation_permissions WHERE user_id=actor AND area_key='bar' AND operation_key='create_counter_sale' AND can_execute
 )) THEN RAISE EXCEPTION 'Counter sale not authorized' USING errcode='42501'; END IF;
 IF p_request IS NULL OR p_expected_total IS NULL OR p_expected_total<=0 OR length(notes_clean)>500 THEN
  RAISE EXCEPTION 'Invalid counter request' USING errcode='22023';
 END IF;
 -- Serialize identical creation attempts. No duplicate account or preparation order on retry.
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('hw53-counter:'||p_request::text,0));
 SELECT * INTO existing FROM private.hw53_counter_requests WHERE request_id=p_request;
 IF FOUND THEN
  IF existing.actor_id IS DISTINCT FROM actor OR existing.raw_items IS DISTINCT FROM p_items OR
   existing.expected_total IS DISTINCT FROM p_expected_total OR existing.notes IS DISTINCT FROM notes_clean THEN
   RAISE EXCEPTION 'Request identifier already used' USING errcode='22023';
  END IF;
  RETURN jsonb_build_object('session_id',existing.session_id,'order_id',existing.order_id,'total_cents',round(existing.expected_total*100)::bigint);
 END IF;
 -- Use the same price/variant/availability validation as approved dine-in.
 q:=private.hw53_quote_dine_in(jsonb_build_object('order_type','dine_in','total',p_expected_total),p_items);
 total:=(q->>'total')::numeric;
 IF total<=0 THEN RAISE EXCEPTION 'Invalid total' USING errcode='22023'; END IF;
 sid:=gen_random_uuid();
 INSERT INTO public.sala_table_sessions(id,table_number,covers,responsible_id,session_kind)
 VALUES(sid,'B-'||sid::text,0,actor,'counter');
 INSERT INTO public.orders(order_type,table_number,notes,status,payment_status,subtotal,cover_charge,total,assigned_waiter)
 VALUES('dine_in','B-'||sid::text,notes_clean,'received','unpaid',total,0,total,actor) RETURNING id INTO oid;
 INSERT INTO public.sala_session_orders(order_id,session_id) VALUES(oid,sid);
 FOR item IN SELECT value FROM jsonb_array_elements(q->'items') LOOP
  INSERT INTO public.order_items(order_id,product_id,product_name,quantity,unit_price,selected_options,line_total)
  VALUES(oid,(item->>'product_id')::uuid,item->>'catalog_name',(item->>'quantity')::integer,(item->>'base_price')::numeric,item->'selected_options',(item->>'line_total')::numeric) RETURNING id INTO iid;
  INSERT INTO public.sala_item_assignments(order_item_id,session_id,person_number,assigned_by) VALUES(iid,sid,0,actor);
 END LOOP;
 INSERT INTO private.hw53_counter_requests(request_id,session_id,order_id,actor_id,raw_items,expected_total,notes)
 VALUES(p_request,sid,oid,actor,p_items,p_expected_total,notes_clean);
 INSERT INTO public.order_events(order_id,actor_id,event_type,details)
 VALUES(oid,actor,'sent_to_kitchen',jsonb_build_object('source','counter','session_id',sid,'total',total));
 RETURN jsonb_build_object('session_id',sid,'order_id',oid,'total_cents',round(total*100)::bigint);
END $fn$;
CREATE FUNCTION public.hw53_counter_create(p_request uuid,p_items jsonb,p_expected_total numeric,p_notes text DEFAULT NULL) RETURNS jsonb
LANGUAGE sql SET search_path TO '' AS $fn$ SELECT private.hw53_counter_create(p_request,p_items,p_expected_total,p_notes) $fn$;
REVOKE ALL ON FUNCTION private.hw53_counter_create(uuid,jsonb,numeric,text),public.hw53_counter_create(uuid,jsonb,numeric,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION private.hw53_counter_create(uuid,jsonb,numeric,text),public.hw53_counter_create(uuid,jsonb,numeric,text) TO authenticated;

-- RELEASE GATES:
-- 1. Audit all session and order constraints, triggers, other RPCs, RLS and direct privileges.
-- 2. Grant create_counter_sale explicitly only after approval and tests.
-- 3. Filter physical Sala and QR views by session_kind='table'; separate counter accounts in Cash.
-- 4. Department queue exposes session_kind and short display identifier, not physical table label.
-- 5. Existing accounting RPCs reserve/confirm by session id with p_person=null; no cover/assignment edits.
-- 6. Cash/Manager summary distinguishes counter from physical tables; total ledger remains common.
-- 7. Existing closure must wait for all relevant preparation departments and zero residual.
-- 8. Persist create request on client before sending; retry same payload/request only.
-- 9. Validate cancellation, abandoned sale, uncertain payment, permission denial, concurrent sales,
--    zero cover, price/variant mismatch, QR exclusion, and unchanged table regression before activation.
-- No data migration or catalog activation in this candidate.
