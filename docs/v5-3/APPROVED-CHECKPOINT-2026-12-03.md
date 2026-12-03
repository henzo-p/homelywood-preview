# HOMELYWOOD V5.3 — CHECKPOINT APPROVATO
Data: 3 dicembre 2026, Europe/Rome.
Snapshot codice prima del presente documento: a93c5cd7b47b78846f73e906f6b7dbd2d2d01613.
Baseline originaria: 5171eb2e893ac0443f8c635f557792f298b37745.
Approvazione utente: "ok perfetto" sul tastierino, seguita da "ok, segna un punto valido come avanzamento e approvazione. poi prosegui".
Approvazione funzionale/UX, non accettazione runtime né autorizzazione a pubblicare componenti non collaudati.

## Scope congelato
- Mangia qui: menu reale IT/EN, design e configuratore approvati; QR permanente per tavolo, registrazione cliente facoltativa, Homelywood ID, approvazione fisica Sala, coperto 1,50 EUR, assegnazioni, riassegnazioni, comande.
- Kitchen e Bar: instradamento per riga, stati indipendenti, totale unico, niente doppio addebito.
- Cassa: tavoli, residui, conti parziali/totali/individuali/condivisi, riserva prima dell'incasso manuale e conferma dopo; alla romana completa per tavoli, candidata.
- Banco Veloce: conto autonomo senza tavolo/QR/coperto, stesso registro pagamenti; divisione semplice solo a video, nessun piano per singole quote, incasso consecutivo e conferma del totale; metodi misti contabilizzati separatamente.
- Bevande rapide staff in Sala e Banco: Shot 3,50 EUR, Drink 7,00 EUR, Birra 6,00 EUR; prezzo unitario modificabile prima dell'invio, senza alterare prezzo standard o menu food. Tastierino condiviso: interi, virgola max due decimali, cancella, ripristina, conferma. Nessun codice Bacco inventato, destinazione Bar. Catalogo beverage completo rinviato.
- Staff: account personale, accesso multiarea uniforme camerieri, Admin/Manager distinti; PIN postazione condivisa differito, nessun account comune con permessi di scrittura.
- Bacco manuale indipendente; asporto successivo, delivery isolato.

## Evidenze
- Baseline: 86 gruppi di verifiche SQL precedenti in rollback, non equivalenti a collaudo corrente.
- Integrazione: 9 file JS syntax check e 23/23 verifiche logiche SQL precedenti; Roma 5/5 aritmetica, Banco 8/8 calcolatore, bevande 11/11 input prezzo, tastierino 12/12 stato numerico. Non sommare come test end-to-end.
- Ultime modifiche: roman-freeze-candidate.sql, quick-beverage-candidate.sql, assets/quick-price-keypad.js e .css, Sala e Cash.
- Nessuna migrazione operativa applicata; nessun esito di test runtime complessivo, browser, PIN o multi-device. Non dichiarare go-live.
- Prossimo step: ambiente isolato con schema coerente e dati sintetici, test SQL transazionali, verifica UI integrata. Modifiche successive solo per regressioni o blocchi del perimetro congelato.
