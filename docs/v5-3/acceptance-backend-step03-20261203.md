# STEP 03 — isolated backend acceptance, 2026-12-03
## Environment and scope
- Frozen functional approval: checkpoint/v5-3-approved-20261203, commit e87d37538c2433f0b7ee4d403e7f6b843667661f.
- Test project szteaeceblbxplnpnrpt, branch v53-integration-acceptance, distinct from shared staging/production project osilbdyogneeeaeaudns.
- Only test database changed; source confirmed zero public hw53 API functions after test.
- Branch initially had 37 recorded migrations, no private schema, and 5/9 key baseline tables. 11 existing main table column definitions matched source. Restored private schema with narrowly scoped usage, applied the 16 missing reference migrations in two ordered batches. No operational records transferred.
- Applied all 15 V5.3 candidate files in two transactional batches, including Roman and quick beverage. The second batch initially failed on missing SQL terminator, rolled back completely; corrected in 4d5120ab94cf9ae17296475ea7c790230a6e8aed and reapplied successfully.
- 18 public hw53 APIs, 7 private hw53 tables. All 7 RLS-enabled, none directly exposed to anon/authenticated according to SELECT/INSERT privilege checks. Restored anon schema usage for the 3 explicit anonymous wrapper APIs; revoked obsolete private insert_customer_order_atomic from PUBLIC and anon in test only.
 
## Executed transaction test — 14 assertions passed
Synthetic test fixture under privileged SQL harness with staff JWT context and explicit grants; not equivalent to actual browser login or RLS tests. Mixed counter sale: CHEESE BURGER 14.00 + 2 Birra at overridden 6.50 = 27.00, zero covers.
1. Counter creation and 2700 cents total.
2. Same create request returns same response.
3. Session counter identity, zero covers, no QR access.
4. Bar queue contains only Birra.
5. Kitchen queue contains only CHEESE BURGER.
6. Cash detail matches lines and zero covers.
7. Bar ready alone leaves aggregate received.
8. Both departments ready => aggregate ready.
9. Payment reservation confirmed.
10. 1000 cents cash recorded, residual 1700.
11. Repeated confirmation leaves one payment row.
12. 1700 cents POS recorded, residual zero.
13. Closure completes linked order.
14. Closed order absent from Bar queue.
All fixture row changes rolled back intentionally. Subsequent read: zero orders, payments, sessions, profiles, auth users, counter requests, reservations, customer requests. Sequences may have advanced.
 
## Catalog compare
Source and test both 95 products, 12 categories and 161 group-variation associations. Source 182 variations and 108 direct links; test 180 and 102. All 180 shared variations matched in functional fields (excluding UUID/timestamps); all shared direct/group associations matched. Product 2213 source display_price 8.00, test null (effective price 8.00 in both): set test display_price to 8.00, verified. Source 9054 available true, test false: deliberately retain blocked 9054 and the existing V5.3 exclusion. Source-only variations 3401/3402 and 6 links to absent Wings codes 2215/2216/2217 deliberately not activated/copied. No new beverage catalog entries; three quick staff drinks use existing candidate mechanism.
 
## Outstanding gates — NO-GO for real payments
- Multi-role QR/Sala/Roman transactional test was blocked before execution by tool security; not a pass. Must test using real dedicated test accounts and matching preview pointed explicitly to isolated branch, not the shared project.
- Browser, actual authenticated and anon authorization/RLS, physical QR scan, customer approval, Roman partial shares, same-role multi-device contention, edge staff invitation, closure and recovery tests outstanding. Current 14 assertions demonstrate backend counter path, not full acceptance.
- Existing preview is not pointed to isolated branch. Do not use it to create real payments.
- No production migration/deploy or branch merge. Keep approved checkpoint untouched.
