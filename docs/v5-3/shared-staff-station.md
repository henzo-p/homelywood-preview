# V5.3 — Staff multiarea / Cassa & Bar condivisa
Decisione approvata 2026-12-03. Checkpoint di progettazione, non attivazione.

## Profilo operativo iniziale uniforme
Tutti i camerieri attivi: Sala (view_tables, create_order, edit_order), Cassa (view_orders, register_payment, close_cash), Kitchen in sola lettura (view_orders); Bar (consultazione e preparazione delle bevande, banco veloce quando implementato). Nessun accesso amministrativo, gestione utenti, rimborsi o aggiornamento cucina con il solo profilo cameriere. Annullamenti articoli e prenotazioni: mantenere autorizzazioni e regole esistenti, non ampliare implicitamente. Admin e Manager restano ruoli distinti.
Applicare tramite autorizzazioni esplicite esistenti, anche all'onboarding di nuovi camerieri. Non lasciare aree con autorizzazioni operazione implicite: staff_has_operation_access oggi concede tutte le operazioni di una area se non esistono righe specifiche. Bar non è ancora una area/operazione implementata. Non utilizzare account Admin condiviso.

## Verifica read-only staging
Un profilo waiter attivo, nessuno inattivo. Il profilo ha Sala accessibile con view_tables/create_order/edit_order; Cassa e Kitchen risultano esplicitamente negate, incluse tutte le operazioni. Nessun RPC PIN o station trovato. Le verifiche attuali usano auth.uid() e profilo attivo, non l'identità selezionata a schermo. Pertanto un PIN locale o la sola selezione del nome non può attribuire in modo affidabile pagamenti a un diverso operatore.

## PC fisso condiviso
Postazione autorizzata, vista consultabile (tavoli, ordini Bar, stato Kitchen) con identità della postazione e accesso limitato alla lettura. Non pubblico/anonimo. Preparazione bozza possibile senza identità personale; prima di una scrittura serve operatore identificato. Selezione operatore + PIN personale 4 cifre, verificato lato server, tastiera fisica e touch. PIN non in chiaro né nel browser; hashing con sale e segreto server, limiti tentativi per account e postazione, revoca/reset, blocco e registrazione eventi di sicurezza. La selezione account rende deterministico il controllo e evita ricerca globale tramite PIN.
Concedere autorizzazione temporanea vincolata a postazione, utente attivo, operazione e identificativo richiesta; non emettere un login generale a partire dal solo PIN. Le RPC devono verificare server-side l'operatore effettivo e permessi a ogni scrittura, registrando identità operatore e postazione. Non accettare actor_id arbitrario dal client e non alterare JWT dal browser. I flussi esistenti auth.uid() richiedono un adattamento esplicito, non un overlay grafico.
Una identificazione per transazione completa, non ogni pulsante. Dopo conferma o annullamento, ritorno automatico alla vista condivisa; scadenza per inattività, ma un incasso riservato resta bloccato fino a riconciliazione verificata. Non consegnare a un altro operatore l'incasso fisico incerto. Stesso request id su retry, niente doppia riscossione. Mostrare operatore attivo durante transazione. Device personale mantiene login personale, senza PIN aggiuntivo.
Tutti i dati e le regole contabili restano comuni; nessun Bacco automatico. Bar e Banco Veloce dipendono da catalogo bevande approvato e routing/conti indipendenti già documentati.

## Test prima dell'attivazione
Cameriere personale e postazione condivisa, permessi uniformi e negazione rimborsi/admin/kitchen write; PIN errato e rate limit; account disattivato; cambio operatore; incasso parziale e finale; pagamento simultaneo sullo stesso conto; rete interrotta dopo incasso fisico; revoca autorizzazione; scadenza e recupero riserva; audit nominativo; cambio operatore dopo conclusione; due conti Banco indipendenti; lettura non autenticata negata.
Obiettivo PIN 1–3 secondi da misurare su hardware reale, non benchmark acquisito.

## Gate
Nessun aggiornamento permessi, credenziali, migrazione o deploy operativo in questo checkpoint. Usare login personali per il servizio finché PIN e identità server non sono verificati. Attivare permessi condivisi con la release coordinata V5.3 e test in ambiente isolato. Non introdurre account comune con accessi di scrittura.
