-- Enable Supabase Realtime for both kitchen order streams in STAGING only.
-- RLS policies remain responsible for deciding which authenticated staff can read rows.
alter publication supabase_realtime
  add table public.orders,
             public.order_items,
             public.customer_orders,
             public.customer_order_items;
