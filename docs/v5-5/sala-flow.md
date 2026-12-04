# V5.5.2 — Sala flow
Base 78ab69d210b0c8136a8cb479215d290ad516119b. New preview branch only. No DB, payment, catalog, permissions, QR registry or other dashboard changes.
- Compact list (desktop two columns) with full item names, price and add; Bacco code hidden only visually; product configuration and exact existing validation preserved.
- Search across menu, category grid on demand, quick drinks as a dedicated category; optional persons and covers outside sticky search rail. Compact table cards and active-first sorting; all 40 numbers retained.
- Compact sticky context, bottom dock/navigation; no new nested product scroll. Draft/catalog and QR return preserve position; only deliberate navigation scrolls.
- Fingerprint-based render on products, people, tables, allocations, bill and order list; unchanged quick buttons retained. Server polling continues and changed data still rendered, including errors and permissions. Bill no longer flashes loading on unchanged session.
- Variant dialog and QR scanner from V5.5.1 retained. Draft, quantity controls, assignment, prices and sending preserved.
- Remaining real phone tests: sticky controls with keyboard, category panel, scroll restoration, QR hardware, cross-device polling, compact cart. Actual end-to-end incasso/auto-close pending from V5.4. No production deployment.
