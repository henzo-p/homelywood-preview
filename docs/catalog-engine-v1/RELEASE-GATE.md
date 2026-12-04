# Catalog Engine V1 — checkpoint and release gate

Status: SQL candidate, NOT applied. Do not copy to supabase/migrations, merge this branch, or execute against production.

- GOLD online: 4bb677b3a7c01b3dc6b1ecc51ef82e5986d3ae74
- UI approved: ed65b3b623df9a3cc371721bf3e1b10c7a0b2e9a, checkpoint/catalog-ui-approved-20261204.
- Production Supabase: osilbdyogneeeaeaudns (read only for development).
- Existing V5.6 acceptance branch szteaeceblbxplnpnrpt is off limits.
- Frozen import/export feature stays out of current phase.

Candidate introduces private metadata and association overlays only; original Bacco data remains intact. Category rules affect inherited associations; direct original links remain unless individually excluded. Explicit product rule wins over category; disabled global variant and hard safety checks win over all. Existing product/category IDs and order snapshots must remain intact.

No write endpoint is provided yet. Next implementation: manager-only transaction with auth.uid(), is_homelywood_manager(), revision optimistic check, row locking, conflict reports, cross-code validation, audit; new categories and products default unpublished; new variants must not implicitly attach to any group. Publication only after language completeness, routing and availability checks. Keep source fields immutable. Separate localized commercial text from Bacco source.

Integration gate: new resolver is side by side. Confirm exact old/new multiset of (product id, option code, label, price) when overlays empty; current baseline 2786 associations / 95 products. Then test product exclusions, category inheritance, direct links, global disable/re-enable, codes 3588/3638 and double burger 3521 guards, concurrent saves, manager/unauthorized role boundaries, draft publication, existing cart price validation, routing kitchen/bar, historical orders. Verify public menu's static catalog migration and Sala/Cassa/quote share one authoritative resolver, preserving existing format and translations. Do not enable feature until all pass on isolated database with catalog-only seed and synthetic test users, no production sessions/payments.

Environment guard: no new paid resources without user approval. No production schema, data, domain, or deployment changes. No automatic promotion.
