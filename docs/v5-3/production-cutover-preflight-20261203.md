# V5.3 — Production cutover preflight (2026-12-03)
Status: BACKUP GATE — NO migration or domain assignment performed.
Frozen checkpoints: pre-release 7e46c4548f7436ec6b95b39b603222a70f0cbac1; tested preview 5c0078c1f2c013f27740c0ec12decaeac339d5bc.
 
## Verified destination
- Supabase homelywood-staging, project osilbdyogneeeaeaudns, ACTIVE_HEALTHY, Henzo-org Pro, EU.
- No open sessions or active orders. No hw53 RPCs yet. Catalog 95 products, 12 categories, 182 variations. One restricted archive batch of owner-authorized removed test records.
- Existing split anonymous catalog policies already correct; service role grants already present. Do not blindly replay isolated-only parity fixes.
- homelywood.app registered/verified in Vercel team but not attached to any project. Current project homelywood-staging-preview remains on prior production consultation deployment.
- Compared 8 key HTML files from the exact tested and release checkpoints, normalizing the intended public project URL/key and test-only banner. 6 match; Sala differs in QR origin allowlist (final domain/current origin), Admin differs in QR URL, label and print gating. These intentional configuration changes require final-domain phone testing. Remaining auxiliary assets and deployment configuration need final audit.

## Gate sequence
1. Owner checks Database > Backups of destination project; confirm backup timestamp and usable recovery path. Automatic daily backups on Pro are not necessarily current. Prefer verified current logical backup and isolated restore rehearsal. Connected tools do not expose backup creation/listing or a backup-specific restoration command; do not invoke project restore (not backup restore). No credentials in chat, no database dump in public repository. Existing archive is not full backup.
2. Securely preserve exact old deployment and edge function sources/settings; verify schema/data backup coverage and recovery path. Supabase backup does not cover Storage object bytes or all project settings. Do not restore production as a test.
3. Quiesce legacy writers and recheck zero active sessions/orders before schema change. Review first 16 functional candidate scripts in manifest, apply only coordinated, validated migration sequence. Last two scripts only where required. No test branch merge or test user copying.
4. Production edge staff invitation final origin/redirect; configure Supabase Auth Site URL and precise redirect allowlist for final domain, test ordinary staff accounts. Do not publish preview with test database on customer domain.
5. Stage exact release build and verify connection target, then attach/assign final domain only at coordinated cutover. Confirm browser/mobile QR, authorization and ordinary staff transaction, independent department statuses, reservation/payment retry and closing. No QR printing or real payment recording before acceptance.
6. If blocked before live traffic, preserve previous consultation site and manual Bacco. If live transactions exist, never restore old DB blindly; reconcile before rollback.
 
No additional production mutation in this preflight. Backup verification outstanding.
