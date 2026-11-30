-- Homelywood Digital MVP: richieste ordini e prenotazioni
-- Eseguire nel SQL Editor del progetto Supabase Homelywood.
-- Le chiavi segrete NON servono in questo script.

create table if not exists public.reservations (
  id uuid primary key default gen_random_uuid(),
  reservation_code text not null unique,
  reservation_date date not null,
  reservation_time text not null,
  party_size integer not null check (party_size between 1 and 12),
  customer_name text not null,
  phone text not null,
  notes text,
  status text not null default 'pending'
    check (status in ('pending', 'confirmed', 'rejected', 'cancelled')),
  created_at timestamptz not null default now()
);

create table if not exists public.customer_orders (
  id uuid primary key default gen_random_uuid(),
  order_code text not null unique,
  order_type text not null check (order_type in ('takeaway', 'delivery')),
  requested_time text not null,
  customer_name text not null,
  phone text not null,
  delivery_address text,
  notes text,
  payment_method text not null,
  payment_status text not null default 'unpaid'
    check (payment_status in ('unpaid', 'pending', 'paid', 'refunded')),
  order_status text not null default 'pending'
    check (order_status in ('pending', 'accepted', 'preparing', 'ready', 'out_for_delivery', 'delivered', 'cancelled')),
  total numeric(10,2) not null check (total >= 0),
  created_at timestamptz not null default now(),
  constraint delivery_requires_address
    check (order_type <> 'delivery' or nullif(trim(delivery_address), '') is not null)
);

create table if not exists public.customer_order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.customer_orders(id) on delete cascade,
  product_name text not null,
  variant_label text,
  quantity integer not null check (quantity > 0),
  unit_price numeric(10,2) not null check (unit_price >= 0),
  line_total numeric(10,2) not null check (line_total >= 0),
  created_at timestamptz not null default now()
);

create index if not exists customer_orders_created_at_idx
  on public.customer_orders (created_at desc);
create index if not exists customer_orders_status_idx
  on public.customer_orders (order_status);
create index if not exists reservations_date_time_idx
  on public.reservations (reservation_date, reservation_time);
create index if not exists customer_order_items_order_id_idx
  on public.customer_order_items (order_id);

alter table public.reservations enable row level security;
alter table public.customer_orders enable row level security;
alter table public.customer_order_items enable row level security;

-- Client pubblico: può inviare richieste, ma non leggere dati personali o ordini.
drop policy if exists "public can create reservations" on public.reservations;
create policy "public can create reservations"
  on public.reservations for insert to anon, authenticated
  with check (true);

drop policy if exists "public can create customer orders" on public.customer_orders;
create policy "public can create customer orders"
  on public.customer_orders for insert to anon, authenticated
  with check (true);

drop policy if exists "public can create customer order items" on public.customer_order_items;
create policy "public can create customer order items"
  on public.customer_order_items for insert to anon, authenticated
  with check (true);

-- Nessuna policy SELECT/UPDATE/DELETE per anon: i dati restano privati al client pubblico.
