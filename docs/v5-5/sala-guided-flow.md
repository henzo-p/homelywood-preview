# V5.5.3 — Sala: guided workflow
Base 89264b83509c11f47da742b4a8d20d058e6bc0a8. New preview branch; no production promotion and no database changes.
- Catalog: one main action, Controlla comanda, enabled only when there are unsent items. Send available only in the review pane. Review shows quantity, price, selected variants/notes, editing and remove actions. Actual send guards, validation, same RPC, uncertain-send lock and draft preservation remain.
- Successful server response opens confirmation with table, quantity and consumption total (not final bill). No fabricated department counts. Nuova comanda, Torna ai tavoli, Vedi comande inviate.
- Shared footer measured with ResizeObserver, banner safe area included; dock and navigation in normal layout within footer instead of independent fixed offsets. Gaps enlarged; three table columns on phones, two on very narrow screens; row actions and category buttons have larger touch separation.
- Existing menu, quick drinks, QR, variants, billing, departments, staff permissions and earlier versions preserved. No new server operations.
- Real device visual/touch tests and authenticated end-to-end send pending. Draft remains page-local. Existing isolated DB shared with earlier previews.
