# V5 production release — publication hardening

2026-12-03. Approved parent: 8428fa0c826e8cf111d40b8e17fe2a19068d1d44. No original page or asset changes. The release build copies only 23 explicitly allowed files to release-public and checks byte equality. Vercel serves only that output directory. Internal docs, SQL, server-side source, test fixtures, CI files and obsolete account previews are intentionally excluded. Git source retains all files. Existing Supabase staging connection unchanged; front-end source and routes are not an authorization boundary. Separate runtime role and authentication checks required before public domain attachment. Backup reported by owner 2026-12-03 15:00:32 CET: archive read and checksums OK; restore not tested. No database or domain changes in this commit.

## Public allowlist
- index.html
- account.html
- workspace.html
- area-sala-live-preview.html
- staff.html
- cash-preview.html
- manager-preview.html
- manager-menu-preview.html
- staff-access.html
- assets/hero-bg.jpg
- assets/logo-header.png
- assets/logo-hero.png
- assets/logo-hero.svg
- assets/logo-optimized.svg
- assets/logo.svg
- assets/manager-menu.css
- assets/manager-menu.js
- assets/navigation.css
- assets/navigation.js
- assets/operations-completion.css
- assets/operations-design.css
- assets/style.css
- assets/homelywood-design-v4.css
