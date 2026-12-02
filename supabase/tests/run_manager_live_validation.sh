#!/usr/bin/env bash
# Requires Docker, Node, Chromium, and local npm packages playwright,
# @supabase/supabase-js, @supabase/realtime-js and ws. Set NODE_PATH as needed.
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
prefix="manager-validation-$$"
network="$prefix-network"
db="$prefix-db"
auth="$prefix-auth"
rest="$prefix-rest"
realtime="$prefix-realtime"
jwt_secret='local-manager-validation-jwt-secret-minimum-length'
password='Local-only-manager-fixture-2026!'
db_password='manager-fixture-db-only'
export MANAGER_SUPABASE_UMD="${MANAGER_SUPABASE_UMD:-$(node -p "require('node:path').join(require('node:path').dirname(require.resolve('@supabase/supabase-js')), 'umd/supabase.js')")}"

docker network create "$network" >/dev/null
cleanup() {
  docker rm -f -v "$auth" "$rest" "$realtime" "$db" >/dev/null 2>&1 || true
  docker network rm "$network" >/dev/null 2>&1 || true
}
trap cleanup EXIT

pg() { docker exec -i "$db" psql -X -U postgres -v ON_ERROR_STOP=1 "$@"; }
wait_for() {
  for attempt in {1..60}; do
    if "$@" >/dev/null 2>&1; then return; fi
    sleep 1
  done
  "$@"
}
docker run --name "$db" --network "$network" --network-alias db -d   -e "POSTGRES_PASSWORD=$db_password" postgres:17-alpine -c wal_level=logical >/dev/null
wait_for docker exec "$db" pg_isready -h 127.0.0.1 -U postgres
pg <<'SQL' >/dev/null
create role anon;
create role authenticated;
create role service_role bypassrls;
create role authenticator login noinherit password 'manager-fixture-db-only';
grant anon, authenticated, service_role to authenticator;
create schema auth;
create schema _realtime;
create schema realtime;
grant usage on schema realtime to anon,authenticated,service_role;
alter default privileges in schema realtime grant select,insert,update,delete on tables to anon,authenticated,service_role;
alter role postgres in database postgres set search_path = auth,public;
create publication supabase_realtime;
SQL

docker run --name "$auth" --network "$network" -d -p 127.0.0.1:55431:9999   -e GOTRUE_API_HOST=0.0.0.0 -e GOTRUE_API_PORT=9999 -e API_EXTERNAL_URL=http://127.0.0.1:55431   -e GOTRUE_DB_DRIVER=postgres -e "GOTRUE_DB_DATABASE_URL=postgres://postgres:$db_password@db/postgres" -e GOTRUE_DB_NAMESPACE=auth   -e GOTRUE_SITE_URL=http://127.0.0.1:55431 -e GOTRUE_DISABLE_SIGNUP=false -e GOTRUE_EXTERNAL_EMAIL_ENABLED=true   -e GOTRUE_MAILER_AUTOCONFIRM=true -e "GOTRUE_JWT_SECRET=$jwt_secret" -e GOTRUE_JWT_DEFAULT_GROUP_NAME=authenticated   -e GOTRUE_JWT_ADMIN_ROLES=service_role -e GOTRUE_JWT_AUD=authenticated supabase/gotrue:v2.186.0 >/dev/null
wait_for curl -fsS http://127.0.0.1:55431/health
for role in manager admin viewer inactive; do
  curl -fsS -H 'Content-Type: application/json' --data "{\"email\":\"$role@example.test\",\"password\":\"$password\"}"     http://127.0.0.1:55431/signup >/dev/null
done

pg -1 < "$root/supabase/tests/manager_live_fixture.sql" >/dev/null
for migration in "$root"/supabase/migrations/2026120209*_manager*.sql   "$root"/supabase/migrations/*_manager_checked_writes.sql "$root"/supabase/migrations/*_manager_association_audit.sql; do
  pg -1 < "$migration" >/dev/null
done
pg <<'SQL' >/dev/null
insert into public.profiles
select id,email<>'inactive@example.test',email in ('manager@example.test','inactive@example.test'),email='admin@example.test'
from auth.users where email in ('manager@example.test','admin@example.test','viewer@example.test','inactive@example.test');
insert into public.manager_addon_groups(id,name) values ('30000000-0000-0000-0000-000000000001','Fixture group');
insert into public.manager_addons(id,group_id,name,price) values
 ('40000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001','Fixture addon',1);
SQL

docker run --name "$rest" --network "$network" -d -p 127.0.0.1:55432:3000   -e "PGRST_DB_URI=postgres://authenticator:$db_password@db/postgres"   -e PGRST_DB_SCHEMAS=public -e PGRST_DB_ANON_ROLE=anon -e "PGRST_JWT_SECRET=$jwt_secret"   public.ecr.aws/supabase/postgrest:v14.4 >/dev/null
wait_for curl -fsS http://127.0.0.1:55432/

docker run --name "$realtime" --hostname realtime-dev.supabase-realtime --network "$network" -d -p 127.0.0.1:55433:4000   -e PORT=4000 -e DB_HOST=db -e DB_PORT=5432 -e DB_USER=postgres -e "DB_PASSWORD=$db_password" -e DB_NAME=postgres   -e 'DB_AFTER_CONNECT_QUERY=SET search_path TO _realtime' -e DB_ENC_KEY=supabaserealtime   -e "API_JWT_SECRET=$jwt_secret" -e SECRET_KEY_BASE=local-manager-validation-realtime-secret-key-base-minimum-length-test-only   -e 'ERL_AFLAGS=-proto_dist inet_tcp' -e APP_NAME=realtime -e SEED_SELF_HOST=true -e RUN_JANITOR=true   supabase/realtime:v2.76.1 >/dev/null
service_token=$(MANAGER_FIXTURE_SECRET="$jwt_secret" node <<'JS'
const {createHmac}=require('node:crypto');
const encode=value=>Buffer.from(JSON.stringify(value)).toString('base64url');
const data=encode({alg:'HS256',typ:'JWT'})+'.'+encode({role:'service_role',exp:Math.floor(Date.now()/1000)+1800});
process.stdout.write(data+'.'+createHmac('sha256',process.env.MANAGER_FIXTURE_SECRET).update(data).digest('base64url'));
JS
)
wait_for curl -fsS 'http://127.0.0.1:55433/api/tenants/realtime-dev/health' -H "Authorization: Bearer $service_token"
pg <<'SQL' >/dev/null
do $$ begin
  execute format('create table if not exists realtime.%I partition of realtime.messages for values from (%L) to (%L)',
    'messages_'||to_char(current_date,'YYYY_MM_DD'),current_date,current_date+1);
end $$;
SQL
pg -1 < "$root"/supabase/migrations/*_manager_private_realtime.sql >/dev/null

node "$root/supabase/tests/manager_live_validation.cjs"
node "$root/supabase/tests/manager_realtime_validation.cjs"

audit_before=$(pg -Atc 'select count(*) from public.manager_association_audit')
pg < "$root/supabase/rollback/manager_private_realtime.sql" >/dev/null
pg < "$root/supabase/rollback/manager_association_audit.sql" >/dev/null
[[ $(pg -Atc 'select count(*) from public.manager_association_audit') == "$audit_before" ]]
[[ $(pg -Atc "select count(*) from pg_trigger where tgname like 'manager_realtime_%' or tgname like 'manager_audit_%'") == 0 ]]
[[ $(pg -Atc "select count(*) from pg_policies where policyname like 'manager_catalog_private_%'") == 0 ]]
pg < "$root/supabase/rollback/manager_checked_writes.sql" >/dev/null
[[ $(pg -Atc "select count(*) from pg_proc where proname in ('manager_apply_checked_batch','manager_set_checked_addon_assignments')") == 0 ]]
[[ $(pg -Atc "select count(*) from pg_proc where proname in ('manager_save_product_batch','manager_save_addon_batch','manager_set_addon_group_assignments')") == 3 ]]
echo 'PASS isolated rollback removes checked RPCs, extension triggers and policies, retains audit history and legacy RPCs'
