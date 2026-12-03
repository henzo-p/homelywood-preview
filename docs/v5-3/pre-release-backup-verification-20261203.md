# V5.3 — Pre-release backup verification

Date: 2026-12-03, 21:01:29 CET (archive creation). Destination: homelywood-staging, PostgreSQL 17.12.

Owner generated a local custom-format pg_dump using PostgreSQL client 19.0. Received archive independently checked: 838090 bytes, PGDMP header present, SHA-256 exactly matches owner-supplied checksum. TOC header lists 1261 entries. Inventory includes auth.users, public profiles, products, categories, variations, orders, table sessions, payments, staff area and operation permissions, private.test_cleanup_archive, and migration history. No database rows, credentials, or backup binary are committed to GitHub. Keep the original encrypted/protected local copy.

Scheduled physical backup from 2026-12-03 02:55:11 CET also verified by owner dashboard screenshot. PITR not enabled. Local logical archive is more recent. Global roles and platform configuration require separate preservation; pg_dump alone is not a full platform backup. Storage object count was zero in destination preflight.

Verification scope: matching SHA-256, archive header and inventory; owner backup script also requested pg_restore listing and read-through before producing checksum. Actual restore to isolated compatible environment has not been demonstrated, and no production restoration was attempted. Production migration and domain assignment remain pending the coordinated release gate. Do not copy test accounts or data into production.
