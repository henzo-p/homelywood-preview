# Homelywood — audit ambiente staging unificato

Data: 2 dicembre 2026

## Riferimento cliente

Il menu approvato da preservare è:

https://henzo-p.github.io/homelywood-preview/index.html#menu

Il blocco dati statico `M` (nomi, descrizioni, categorie e prezzi) è stato mantenuto identico alla versione pubblicata di riferimento. Il menu non è stato sostituito con il catalogo grezzo Bacco.

## Ambiente unico

- Repository: `henzo-p/homelywood-preview`
- Branch di integrazione: `staging/unified-menu-2027-v1`
- Branch staging di destinazione: `staging/role-experience-v1`
- Supabase staging: `osilbdyogneeeaeaudns` (eu-west-1)
- Tutte le pagine attive verificare in questo ramo usano lo stesso URL Supabase e la stessa publishable key staging.
- Nessuna modifica al progetto Supabase produzione `zycjsrdarogtbuxodncr`.
- Nessun deploy Pages eseguito: il sito pubblico resta invariato.

## Pagine integrate

- `index.html`: menu 2027, carrello, prenotazioni e richiesta ordini.
- `account.html`: accesso, registrazione, recupero password e Homelywood ID.
- `staff.html`: Kitchen Dashboard.
- `manager-preview.html`: area manager.
- `account-preview.html` e `account-test.html`: pagine precedenti non collegate alla navigazione principale; puntano comunque allo stesso staging.

Il link Homelywood ID è stato attivato dall'header e dal riquadro Home.

## Personalizzazione menu

Il configuratore è stato reinserito prima del carrello:

1. selezione del piatto e dell'eventuale formato;
2. selezione delle aggiunte e delle rimozioni disponibili;
3. aggiornamento del prezzo;
4. pulsante **AGGIUNGI AL CARRELLO**;
5. possibilità di riaprire e modificare la personalizzazione dal carrello.

Le associazioni sono lette da `products`, `variations`, `bacco_product_variations` e `bacco_group_variations` nello staging. La verifica del catalogo ha trovato 39 prodotti del menu con opzioni effettivamente associate. Le opzioni negative e di rimozione presenti nei collegamenti diretti (ad esempio NO BUN, NO GARNISH, NO CONTORNO, - LETTUCE, - TOMATOES, - COCUMBER e NO VERY HOT !!!) vengono mantenute per i prodotti a cui Bacco le associa.

Il prezzo base, i nomi e le descrizioni restano quelli del menu approvato; i delta delle opzioni provengono dal catalogo varianti staging.

Articoli come Buffalo House e Classic Chicken Wings non hanno attualmente una corrispondenza utilizzabile nel catalogo prodotti staging. Restano nel menu approvato e possono essere richiesti come righe testuali, ma non hanno un codice Bacco/varianti associati nello staging. Anche salse e birre non collegate al catalogo Bacco non ricevono un codice prodotto.

## Invio ordini

È stata aggiunta la migration:

`supabase/migrations/20261202200000_submit_customer_order_atomic.sql`

La funzione `public.submit_customer_order(jsonb,jsonb)`:

- crea ordine e righe in un'unica transazione;
- verifica campi obbligatori, quantità, importi e totale;
- salva `bacco_product_code`, `variant_label` e `selected_options`;
- usa `idempotency_key` per evitare la duplicazione dello stesso invio;
- è stata applicata al solo progetto Supabase staging.

Test SQL in transazione come ruolo `anon`: due invocazioni con la stessa chiave hanno prodotto una sola riga ordine e una sola riga articolo; la transazione di test è stata annullata con rollback. Nessun ordine di prova è rimasto nel database.

## Verifiche eseguite

- Sintassi JavaScript dell'inline script: superata.
- Dati statici del menu confrontati con la pagina di riferimento: identici.
- URL Supabase e publishable key tra le pagine: uniformi sullo staging.
- Riferimenti locali HTML/CSS/asset: nessun riferimento mancante rilevato.
- RLS: inserimento pubblico ordini/articoli presente; lettura e aggiornamento ordini riservati allo staff.
- Realtime: `customer_orders`, `customer_order_items`, `orders` e `order_items` presenti nella publication.
- La Kitchen Dashboard legge entrambi i modelli ordini e visualizza le etichette delle personalizzazioni.

## Limiti ancora aperti — non dichiarare il sistema pronto per l'esercizio

- Non è stato eseguito un test browser end-to-end sul sito pubblicato.
- Nel progetto staging è presente un solo profilo customer con flag admin; non è disponibile un account kitchen dedicato per verificare il login e l'intero ciclo operativo da browser.
- Il menu invia gli ordini a Supabase e la cucina li vede nella Kitchen Dashboard; non è attivo l'invio automatico a Bacco.
- SumUp e i pagamenti online non sono collegati: gli ordini sono unpaid, con pagamento al ritiro/consegna.
- Cash Dashboard, Delivery Dashboard e dashboard operative waiter/cashier/delivery non sono ancora implementate.
- Restano due modelli ordini (`customer_orders/customer_order_items` e `orders/order_items`); la Kitchen Dashboard legge entrambi, ma non è stata ancora eseguita una migrazione a un modello canonico unico.
- Prenotazioni e richieste ordini sono collegate allo staging; la verifica browser reale richiede un account di test e un deploy preview separato.

