# V5.3 production stability audit — 2026-12-03

Production remains on 4bb677b3a7c01b3dc6b1ecc51ef82e5986d3ae74 / dpl_C78atVmdSj3TCTGRUNufTPYGogis. No production writes, permission changes, account creation, payment, or deployment promotion in this audit. Two open counter sessions identified by owner as intentional tests; leave untouched.

## Verified
- Previous HTTP audit: 9 primary HTML pages HTTP 200 and exact match with release; 14 supporting resources HTTP 200; 45 frontend RPC names present; 7 new private tables with RLS and no direct browser grants; zero public tables without RLS. Anonymous RPC execution limited to three approved V5.3 customer functions among 45 referenced APIs.
- Production source review: staff access checks active profile, role/explicit permissions; approval checks request status, session revision, price revalidation; routing is database-owned; payment reservations require current bill totals, actor, method, amount and idempotent request; confirmation uses session row lock and matching reservation; Roman split distributes remainder cents; closure requires no balance, no reconciliation, no pending transfer/request and ready/completed/cancelled orders. Source review, not new multi-device acceptance.
- Two owner-created counter requests linked to two distinct sessions and orders, complete item routing and Bar progress, zero covers; left intact.
- Previous runtime-log query no error/fatal groups returned (not browser console coverage).
- Security Advisor: 0 errors, 2 warnings (authenticated SECURITY DEFINER executable, leaked password protection), 1 information (RLS no policy); review separately without widening grants.

## Auth candidate
Commit a221da4017697d30c53eb0c7c1608ef4cdc5491b changes only account.html and vercel.json relative to production. Captures link type before Supabase initializes, prevents async API calls inside onAuthStateChange, verifies password session matches link/event, validates account before updating password, displays confirmation after clearing form, and adds temporary redirects from old account routes. 13 isolated logic assertions passed using a query-parser shim, not real browser/Auth session. Supabase documented async callback deadlock: https://supabase.com/kb/troubleshooting/why-is-my-supabase-api-call-not-returning-PGzXw0 .
Preview deployment dpl_9Lwa58WLMXgvsuqKurPsPf1qSqkp READY; account.html and account.html?mode=reset HTTP 200, content matches Git file plus Vercel injected preview script. Old account-preview.html and account-test.html still HTTP 404 through Vercel fetch, including query variant. Do not mark redirects fixed or promote candidate without real recovery/invite acceptance. Original production untouched.

## Remaining
- Production TEST 01 and Admin TEST 02 passed by owner; ordinary Staff TEST 03 deferred by owner.
- Confirm actual invitation/password recovery links and session behavior on preview, fix and verify legacy redirect independently.
- Generate permanent QR via admin UI only once actual table list confirmed; no QR registry records at audit.
- Real role-specific approval, payment, retry/concurrency, and closing tests on dedicated fixtures. No claim of full production certification. Preserve Bacco manual operation and disabled delivery/takeaway scope.
