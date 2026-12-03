# V5.3 — Local recovery acceptance, 2026-12-03

Owner executed the corrected local recovery script on Mac M1, PostgreSQL 17.12, Unix socket only, database hw53_retry_211714. Source archive HOMELYWOOD_PRE_V53.dump, created 21:01:29 CET. Owner terminal output: SHA256 OK; restore completed; no modification to Supabase. Initial attempt failed because auth schema did not exist; corrected procedure created schemas and dependencies before selecting archive contents.

## Counts (destination preflight vs restored)

| Item | Expected | Restored |
|---|---:|---:|
| Products | 95 | 95 |
| Categories | 12 | 12 |
| Variations | 182 | 182 |
| Auth accounts | 8 | 8 |
| Profiles | 8 | 8 |
| Orders | 1 | 1 |
| Payments | 3 | 3 |
| Sessions | 1 | 1 |
| Open sessions | 0 | 0 |
| Cleanup archive batches | 1 | 1 |
| Tracked migrations | 54 | 54 |

PASS 11/11 count comparisons, based on owner's supplied terminal output and preceding destination SQL query. Successful selective restore of public, private, auth and supabase_migrations into isolated local PostgreSQL. Not a complete managed Supabase restore: ownership and ACL intentionally excluded, roles locally provisioned, publications/subscriptions excluded, platform configuration and Edge Functions outside dump. Counts do not demonstrate row-by-row equality or authorization parity. No credentials or backup binary committed. Preserve original protected archive and stop local instance; remove temporary restored data securely when no longer needed.

## Release gate
Application data recovery rehearsal completed. Production remains unchanged by this test. Before actual cutover, quiesce legacy writers and verify database state again, coordinate migrations, production Edge Function, domain assignment and Auth URLs, then verify staff/QR/payment operations. No production service activation or real payments before final acceptance.
