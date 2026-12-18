# SumUp — candidato 18/12/2026, non attivo

Base congelata: 39638c4ba8045a19d9f5420bed099e93e7c31061. Nessuna modifica al menu, alla cassa o al DB live.
Il componente provider.cjs parla con l'API Hosted Checkout, solo lato server. Non esiste ancora alcun endpoint pubblico che lo invochi. Test locali con fetch simulato: node --test server/sumup/provider.test.cjs (18 test).

## Gate prima della pubblicazione
- Ambiente di test realmente separato da osilbdyogneeeaeaudns, che nonostante il nome staging serve il dominio pubblico. Non inserire comande/incassi di collaudo nel DB live.
- Interfaccia IT/EN per Mangia qui: PAGA ORA / PAGA DOPO; il tavolo va aperto dallo staff. Paga dopo continua esattamente sul percorso attuale, con conferma Sala.
- Per Paga ora: creare una riserva durevole con id univoco, accesso/devices vincolati alla sessione e preventivo autoritativo da private.hw53_quote_dine_in. Bloccare quantità/prezzo e proteggere da chiusura, variazione e cambio conto durante il tentativo; non usare un importo ricevuto dal browser. Coperti: già inclusi nel conto della sessione, addebito una sola volta per persona se dovuto; se persona o quota non determinabile, sospendere prima di incassare.
- Verificare che un checkout pendente non sia un ordine già valido. Webhook e ritorno cliente devono solo innescare la verifica autenticata presso SumUp; verificare id, riferimento, merchant, EUR, centesimi e transazione riuscita. Non fidarsi di PAID dal client. Non reinviare POST in caso di esito incerto; cercare il riferimento prima di risolvere.
- Nuova funzione di finalizzazione transazionale con autorizzazione server dedicata (non simulare auth.uid di un cassiere), guardia idempotente e vincolo univoco su checkout e transazione. Inserire comanda, righe e incasso online insieme, con corretta allocazione per persona e gli stessi routing e controlli catalogo. Non chiamare la RPC staff-only come se fosse pagamento POS. Il pagamento anticipato confermato rende la comanda valida senza ulteriore intervento Sala; se non finalizzabile, stato di riconciliazione e procedura di rimborso esplicita, senza secondo addebito.
- Separare incassi online da cash e pos: aggiornare DB, viste, riepilogo, storni, e meccanismi di chiusura. Non chiudere automaticamente un tavolo aperto per nuovi ordini soltanto perché la singola comanda anticipata è saldata.
- Mantenere segreti solo in server, sandbox e live distinti; attivazione disabilitata di default. Verifica brand Homelywood e disponibilità wallet su iPhone/Android. Le mance gestite dal provider non devono conteggiare due volte il valore della comanda; sospendere riconciliazione se differenze non modellate.
- Test di integrazione: pagato/rifiutato/scaduto, rete interrotta prima/dopo incasso, doppio tap e webhook duplicato, prezzi/varianti e coperto, concorrenza due telefoni/staff, annullamento/rimborso, incasso misto, chiusura. Dopo sandbox, test reale controllato da €1 autorizzato; poi rilascio pilota con interruttore e rollback. 
- Pagamento dell'intero conto tavolo e pagamenti online del residuo: dopo il collaudo della fase 1. Bacco invariato.

Fonti tecniche ufficiali: https://developer.sumup.com/online-payments/checkouts/hosted-checkout/ e https://developer.sumup.com/api/checkouts/get/.
