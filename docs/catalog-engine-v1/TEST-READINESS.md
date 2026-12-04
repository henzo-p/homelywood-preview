# Test readiness — 04 December 2026

The actual PostgreSQL integration test is **NOT executed**. Current local sandbox has no postgres/psql/initdb, no cached packages, and no DNS for registry.npmjs.org. No project created and no production write performed.

Test script: candidate-integration-test.sql. Requires a separate verified Supabase/PG environment with the exact GOLD schema, auth triggers and catalog-only seed (95 products, 12 categories, 182 variants). Run as postgres with explicitly set isolated environment marker, only after applying both candidate scripts on the isolated target. It creates two synthetic users in a transaction, checks actual API calls as authenticated role, verifies rollback, then rolls back all fixture changes. Do not copy real users or sessions. The test marker is not a replacement for checking project identity.

Remaining gates: prepare isolated environment, execute DDL and full test (correct errors if found), test re-enable/default, concurrency with actual legacy saves, public/staff catalog integration, browser testing, approval. A new paid Supabase branch requires explicit cost approval; the V5.6 failed-migration branch is not to be reused. No rollout authorized by this file.
