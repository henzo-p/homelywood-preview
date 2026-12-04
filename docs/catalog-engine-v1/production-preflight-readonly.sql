-- Read-only preflight. Compare to current GOLD before release; never run the release package from a browser.
SELECT count(*) AS products FROM public.products;
SELECT count(*) AS active_sessions FROM public.sala_table_sessions WHERE closed_at IS NULL;
SELECT count(*) AS pending_checkout FROM private.hw53_checkout_reservations WHERE state='reserved';
SELECT count(*) AS pending_customer_requests FROM private.hw53_dine_requests WHERE status='pending';
SELECT to_regnamespace('hw_catalog_candidate') AS existing_candidate_schema;
SELECT md5(pg_get_functiondef('private.hw53_allowed_options(integer,integer)'::regprocedure)) AS option_function_hash,md5(pg_get_functiondef('private.hw53_quote_dine_in(jsonb,jsonb)'::regprocedure)) AS quote_hash,md5(pg_get_functiondef('private.hw53_snapshot_department()'::regprocedure)) AS routing_hash,md5(pg_get_functiondef('public.get_staff_product_variations(uuid)'::regprocedure)) AS staff_reader_hash;
