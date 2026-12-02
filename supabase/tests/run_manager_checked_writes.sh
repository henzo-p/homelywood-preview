#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
scratch=$(mktemp -d)
container=$(docker run --rm -d --network none -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17-alpine -c wal_level=logical)
trap 'docker stop "$container" >/dev/null 2>&1 || true; rm -rf -- "$scratch"' EXIT

pg() { docker exec -i "$container" psql -X -U postgres -v ON_ERROR_STOP=1 "$@"; }

for attempt in {1..60}; do
  # The image uses a temporary socket-only server during initialization.
  if docker exec "$container" pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
docker exec "$container" pg_isready -h 127.0.0.1 -U postgres >/dev/null

pg -1 < "$root/supabase/tests/manager_prerequisites_fixture.sql" > /dev/null
for migration in "$root"/supabase/migrations/2026120209*_manager*.sql "$root"/supabase/migrations/*_manager_checked_writes.sql; do
  pg -1 < "$migration" > /dev/null
done
pg -1 < "$root/supabase/tests/manager_checked_writes.sql" > /dev/null
echo 'PASS: rollback, price batches, field validation, scope, assignments, settings and audit'

# Demonstrate the existing gap on a fresh database with only platform roles
# and a publication. The globals anon/authenticated already exist in the fixture.
pg -c 'create database baseline_check' > /dev/null
pg -d baseline_check -c 'create publication supabase_realtime' > /dev/null
pg -d baseline_check -1 < "$root/supabase/migrations/20261130_mvp_orders_reservations.sql" > /dev/null 2>&1
if pg -d baseline_check -1 < "$root/supabase/migrations/20261201234858_kitchen_orders_realtime.sql" > "$scratch/empty-chain" 2>&1; then
  echo 'Unexpectedly reproduced the kitchen baseline on the empty database' >&2
  exit 1
fi
grep -Fq 'relation "public.orders" does not exist' "$scratch/empty-chain"
if pg -d baseline_check -1 < "$root/supabase/migrations/20261202093306_manager_menu_pricing_v1.sql" > "$scratch/empty-chain" 2>&1; then
  echo 'Unexpectedly reproduced Manager without its prerequisites' >&2
  exit 1
fi
grep -Fq 'relation "public.categories" does not exist' "$scratch/empty-chain"
echo 'PASS: reproduced the missing prerequisites of the repository chain'

actor="set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-000000000001';"
product_update() {
  local name=$1
  printf "select public.manager_apply_checked_batch('product','[{\"id\":\"20000000-0000-0000-0000-000000000001\",\"patch\":{\"display_name\":\"%s\"},\"expected\":{\"display_name\":null}}]');" "$name"
}
wait_for_lock_holder() {
  local label=$1
  for attempt in {1..80}; do
    if [[ $(pg -Atc "select count(*) from pg_stat_activity where application_name='$label' and wait_event='PgSleep'") == 1 ]]; then
      return 0
    fi
    sleep 0.1
  done
  echo "Lock holder did not start: $label" >&2
  return 1
}
expect_conflict() {
  local label=$1
  local statement=$2
  if pg --set=VERBOSITY=verbose -c "$actor $statement" > "$scratch/$label" 2>&1; then
    echo "Expected a conflict: $label" >&2
    return 1
  fi
  grep -q 'PT409: manager_conflict' "$scratch/$label"
}

pg -c "set application_name='manager_row_writer'; $actor begin; $(product_update Winner) select pg_sleep(3); commit;" > "$scratch/row-writer" &
writer=$!
wait_for_lock_holder manager_row_writer
expect_conflict row "$(product_update Loser)"
wait "$writer"
[[ $(pg -Atc 'select display_name from public.products where bacco_code=101') == Winner ]]
echo 'PASS: two concurrent sessions with the same product snapshot yield one winner'

# A legacy/direct SQL writer acquires a row-exclusive table lock before
# inserting into the previously empty group. The checked replacement waits and
# then sees the new link, rather than deleting it based on the stale empty set.
pg -c "insert into public.manager_addon_groups(id,name) values ('30000000-0000-0000-0000-000000000002','Concurrent fixture');" > /dev/null
pg -c "set application_name='manager_link_writer'; $actor begin;
insert into public.manager_product_addon_groups(product_id,group_id)
values ('20000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000002');
select pg_sleep(3); commit;" > "$scratch/link-writer" &
writer=$!
wait_for_lock_holder manager_link_writer
expect_conflict link "select public.manager_set_checked_addon_assignments('30000000-0000-0000-0000-000000000002','{}','{}','{}','{}');"
wait "$writer"
[[ $(pg -Atc "select count(*) from public.manager_product_addon_groups where group_id='30000000-0000-0000-0000-000000000002'") == 1 ]]
echo 'PASS: association compare-and-set detects a concurrent insert into an empty set'

# Rollback removes only the additive RPCs. The approved legacy clients retain
# the same signatures, grants and behavior.
pg -1 <<'SQL' > /dev/null
drop function public.manager_apply_checked_batch(text,jsonb);
drop function public.manager_set_checked_addon_assignments(uuid,uuid[],uuid[],uuid[],uuid[]);
SQL
[[ $(pg -Atc "select count(*) from pg_proc where proname in ('manager_save_product_batch','manager_save_addon_batch','manager_set_addon_group_assignments')") == 3 ]]
echo 'PASS: rollback preserves the three legacy RPCs'
