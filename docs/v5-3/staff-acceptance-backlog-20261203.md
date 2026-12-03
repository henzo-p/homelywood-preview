# Homelywood Digital — Collaudo staff e backlog pre-apertura

Data: 3 dicembre 2026, Europe/Rome. Produzione V5.3: commit 4bb677b3a7c01b3dc6b1ecc51ef82e5986d3ae74. Documento di lavoro, nessun cambio al deploy o al database.

## P0-01 — Chiusura automatica al saldo confermato (approvato)
- Residuo positivo: sessione aperta. Residuo zero dopo conferma incasso: chiusura automatica lato server, anche se il cassiere non ha il permesso di chiusura manuale.
- Conservare i controlli esistenti: nessuna riconciliazione, eccedenza, richiesta cliente/trasferimento o prenotazione incasso pendente; tutte le comande pronte/completate/annullate. Se preparazione in corso, mantenere stato saldato e chiudere automaticamente all'ultimo avanzamento utile; rivalutare anche gli altri impedimenti risolti. Non perdere comande.
- Atomicità, idempotenza, lock sessione prima delle comande, log chiusura, nessuna duplicazione incassi, QR permanente invariato. Verificare anche quote personali/romana, retries e concorrenza. Distinguere il pagamento confermato da quello solo preparato. Nessuna emissione automatica su Bacco.
- Chiusura manuale non più necessaria nel flusso ordinario; mantenere eventuale gestione eccezioni riservata e verificare UI dopo chiusura.
- Caso di riferimento: tavolo 2, 4 coperti, 51,50 EUR consumazioni, 6 EUR coperti, 20 EUR contanti e 37,50 EUR POS simulati; residuo zero, sessione aperta, entrambe le comande pronte. Cassiere senza close_cash. Non alterare retroattivamente dati di prova senza decisione esplicita.
- Testare prima su ambiente isolato e con account effettivi non Admin. Valutare esplicitamente Banco Veloce prima di estendere l'autochiusura a quel flusso.

## Backlog UX (prossimo aggiornamento)
- UX-01: riepilogo Sala mobile compatto; quantità/prezzo visibili; note, varianti e assegnazioni espandibili; totale consumazioni, coperti, tavolo distinti; invio raggiungibile; desktop invariato.
- UX-02: nascondere pannelli di aree non autorizzate invece di mostrare messaggi di diniego; mantenere controlli server.
- UX-03: riepilogo articoli Cassa compatto.
- UX-04: rimuovere residui staging/Bacco staging e diciture obsolete su assegnazioni locali; testo menu IT/EN coerente con sola modalità Mangia qui, senza asporto/delivery.

## Evidenze finora
- QR permanenti 40/40, tavolo 1 testato fino a chiusura; nuova riapertura riferita dall'utente ma non confermata da query. 
- Tavolo 2: operatore Sala apre, 4 coperti, invia 4 piatti attribuiti a persone 1–4; operatore Cucina non Admin accetta e porta a pronto; operatore Sala con accesso Bar porta 2 bevande a pronto. Cassa non Admin visualizza 57,50 EUR e registra due incassi simulati senza duplicati. Chiusura manuale disabilitata come atteso per le autorizzazioni attuali. Suono e sincronizzazione senza refresh non attestati separatamente.
- Da completare: approvazione/rifiuto QR da account Sala in produzione, nuovo ciclo stesso QR verificato a DB, quote personali/romana e isolamento concorrente, Banco Veloce, recovery/inviti, verifica fisica su dispositivi del locale e backup post QR. Tenere separati test e incassi reali.
