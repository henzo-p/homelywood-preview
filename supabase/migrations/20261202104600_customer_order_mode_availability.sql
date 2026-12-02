-- Homelywood customer fulfillment modes and server-side availability enforcement
-- Staging migration: feature/manager-menu-pricing-v1

alter publication supabase_realtime add table public.products, public.categories;

alter table public.customer_orders
  drop constraint if exists customer_orders_order_type_check;

alter table public.customer_orders
  add constraint customer_orders_order_type_check
  check (order_type = any (array['takeaway'::text, 'delivery'::text, 'dine_in'::text]));

create or replace function public.enforce_customer_order_item_mode_availability()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_order_type text;
  v_product_name text;
  v_mode_allowed boolean;
begin
  select co.order_type
    into v_order_type
  from public.customer_orders as co
  where co.id = new.order_id;

  if not found then
    raise exception 'Ordine non trovato.';
  end if;

  select
    p.name,
    case v_order_type
      when 'dine_in' then coalesce(p.dine_in_override, c.dine_in_allowed)
      when 'takeaway' then coalesce(p.takeaway_override, c.takeaway_allowed)
      when 'delivery' then coalesce(p.delivery_override, c.delivery_allowed)
      else false
    end
    into v_product_name, v_mode_allowed
  from public.products as p
  join public.categories as c on c.id = p.category_id
  where p.bacco_code = new.bacco_product_code
    and p.available = true
    and c.active = true;

  if not found then
    raise exception 'Il prodotto non è più pubblicato o non è disponibile nel catalogo.';
  end if;

  if not coalesce(v_mode_allowed, false) then
    raise exception 'Il prodotto "%" non è disponibile per la modalità selezionata (%).', v_product_name, v_order_type;
  end if;

  return new;
end;
$$;

drop trigger if exists trg_customer_order_item_mode_availability
  on public.customer_order_items;

create trigger trg_customer_order_item_mode_availability
before insert or update of order_id, bacco_product_code
on public.customer_order_items
for each row
execute function public.enforce_customer_order_item_mode_availability();
