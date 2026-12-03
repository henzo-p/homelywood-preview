# Backend candidate — MANGIA QUI
- Additive private request queue, session capability and separate device/request capability; no legacy writes until staff approves.
- Existing approved V5.2 code/functions left untouched. Server price validation derived from current customer validator, stored and checked again at approval. Current Sala validator is unchanged: parity and menu modifier edge cases must be tested before release.
- A request is assigned to one person (or unassigned) at approval; existing Sala assignment features remain. No automatic extra cover. Guest has no access to table-wide data.
- No new orders accepted after first session payment (conservative for launch); reject outstanding requests before closure. Pending close guard, legacy endpoint isolation, frontend, session access rotation/rate limiting and rollback regression not yet complete. Do not apply candidate to shared DB until these gates pass. Rollback SQL is for unused candidate only, never drop live request history.
- No Bacco calls, no Asporto/Delivery in candidate endpoint.
