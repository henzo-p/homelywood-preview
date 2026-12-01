# Homelywood Digital — Audit ambiente test ruoli
Data: 2 dicembre 2026
Branch di lavoro: `staging/role-experience-v1`
Base: `menu-v14-preview`

## Obiettivo
Preparare un unico ambiente di test per verificare le esperienze Cliente, Operatore, Cucina, Manager e Admin senza modificare il sito live, senza inviare ordini a Bacco e senza pagamenti reali.

## Ambienti rilevati
- GitHub repository: `henzo-p/homelywood-preview`
- Branch base UI: `menu-v14-preview`
- Supabase produzione: progetto `homelywood-digital` (`zycjsrdarogtbuxodncr`)
- Supabase test: progetto `homelywood-staging` (`osilbdyogneeeaeaudns`), regione `eu-west-1`, stato ACTIVE_HEALTHY
- Le credenziali pubbliche non vanno duplicate in questo documento.

## Stato UI rilevato
- `menu-v14-preview/index.html`: esperienza cliente/menu v14.
- `menu-v14-preview/staff.html`: Kitchen Dashboard; attualmente accetta soltanto ruoli `kitchen` e `manager` e punta al progetto Supabase di produzione. Non va riutilizzata in staging senza cambiare configurazione.
- `feature/homelywood-id-auth-v1/account.html`: login/registrazione Homelywood ID collegato al progetto `homelywood-staging`; il trigger server assegna il ruolo cliente.
- `feature/area-sala/area-sala-preview.html`: prototipo sala con dati fittizi, senza Supabase/Auth.
- `manager-customer-portal-preview/manager-preview.html`: prototipo manager con dati dimostrativi, senza dati reali.
- `feature/kitchen-magazzino/staff.html`: estensione della Kitchen Dashboard con modulo magazzino; ancora collegata al progetto di produzione e accessibile solo a kitchen/manager.
- `feature/operatore-sala/docs/OPERATORE_SALA_SPEC.md`: specifica del ruolo `waiter`, permessi operativi, audit obbligatorio e vincolo di non inviare a Bacco/pagamenti reali durante la fase di test.

## Backend staging rilevato
Tabelle già presenti: `profiles`, `categories`, `products`, `variations`, `bacco_product_variations`, `bacco_group_variations`, `orders`, `order_items`, `order_events`, `reservations`, `customer_orders`, `customer_order_items`, `kitchen_product_locations`, `homelywood_ids`, `user_consents`, `staff_management_audit`.

Ruoli applicativi presenti nel vincolo di `profiles.role`: `customer`, `waiter`, `cashier`, `manager`, `delivery`, `kitchen`. Admin è rappresentato da `profiles.is_admin`; manager anche da `profiles.is_manager`. Non aggiungere un valore `admin` a `role` senza migrazione e decisione esplicita.

Sono state rilevate 20 migrazioni staging, comprese quelle per:
- schema baseline e sicurezza atomica ordini;
- Homelywood ID e consensi;
- ruoli staff/manager/admin;
- directory staff admin;
- hardening profili e magazzino;
- ordini tavolo atomici;
- catalogo e varianti menu 2027;
- varianti staff e pricing ordini.

## Utenti staging
Al momento dell'audit, `profiles` contiene un solo profilo attivo con ruolo `customer`. Non risultano account staging per waiter, kitchen, cashier, manager o admin. Quindi i flussi multi-ruolo non sono ancora collaudabili end-to-end.

## Sicurezza: punti da verificare prima del test
- Le policy RLS per `customer_orders` e `customer_order_items` consentono INSERT ad anon e authenticated con `WITH CHECK true`; verificare che i vincoli server-side impediscano dati incoerenti e accesso incrociato ai record.
- La lettura ordini cliente della tabella `customer_orders` non risulta tra le policy elencate: il portale cliente non deve mostrare ordini finché non è definita una lettura limitata al proprietario o una funzione RPC equivalente.
- Le funzioni SECURITY DEFINER esposte all'utente autenticato devono essere verificate una per una: alcune controllano esplicitamente il ruolo nel corpo funzione, altre sono helper booleani. Il warning Supabase non equivale automaticamente a una vulnerabilità, ma richiede revisione delle autorizzazioni.
- `staff.html` di v14 punta a produzione: non collegarlo al test così com'è.
- Il prototipo sala non ha autenticazione né persistenza; il prototipo manager usa dati statici. Entrambi sono UI di riferimento, non strumenti operativi.

## Sequenza di lavoro
1. Congelare questa branch di test e mantenere intatti `main`, `menu-v14-preview` e produzione.
2. Verificare funzioni/RLS staging e definire una matrice permessi server-side per customer, waiter, kitchen, cashier, manager, admin.
3. Preparare una configurazione frontend staging unica, con un solo login e routing per ruolo.
4. Integrare le UI già esistenti: cliente/Homelywood ID, sala waiter, cucina, cassa, manager, admin.
5. Creare account di test separati per ciascun ruolo (assegnazione staff solo via procedura admin controllata).
6. Eseguire test di isolamento, workflow ordini e audit log.
7. Solo dopo esito positivo, preparare PR per revisione. Nessun merge automatico.

## Limiti della fase
- Nessuna chiamata a Bacco, stampa cucina o cassa fisica.
- Nessun pagamento SumUp live o rimborso.
- Nessuna modifica allo schema produzione.
- Nessun dato personale reale nei test.


## Approfondimento permessi e flussi (verifica read-only)
- `profiles.role` non contiene `admin`: il privilegio admin è gestito da `is_admin=true`. Manager è gestito da `is_manager=true` oppure `is_admin=true`. L'interfaccia deve calcolare il profilo effettivo con questi flag, senza inventare un ruolo admin nell'enum.
- `has_staff_role()` include waiter, cashier, manager, delivery e kitchen; `has_kitchen_role()` include soltanto kitchen e manager.
- `create_staff_table_order_atomic()` richiede un utente autenticato con ruolo waiter/cashier/manager (o manager abilitato) e crea evento `sent_to_kitchen`.
- `staff_update_customer_order_status()` richiede kitchen/manager e applica transizioni di stato controllate.
- `manager_list_customers()` verifica esplicitamente `is_homelywood_manager()`; `admin_list_staff()` verifica esplicitamente `is_homelywood_admin()`.
- Le funzioni SECURITY DEFINER analizzate verificano l'identità e/o il ruolo nel corpo funzione; il warning Supabase sui permessi EXECUTE va comunque chiuso con una revisione puntuale e una matrice di test.
- `customer_orders` non ha una colonna `customer_id` e non ha una policy SELECT per il cliente. È quindi un flusso ordini ospite/staff, non ancora un archivio ordini personale collegato a Homelywood ID. Non promettere al cliente uno storico personale finché non viene progettato e protetto questo collegamento.
- Le policy attuali consentono INSERT anonimo/autenticato su `customer_orders`, `customer_order_items` e `reservations`; validare i payload lato funzione/server e non esporre letture pubbliche.
- Il profilo staging presente è customer; non è stato creato o promosso alcun account staff/admin durante l'audit.


## Implementazione iniziale su branch staging/role-experience-v1
Completata il 2 dicembre 2026:
- Creato il branch `staging/role-experience-v1` partendo da `menu-v14-preview`; nessun merge su main o sul branch v14.
- Copiata `account.html` da `feature/homelywood-id-auth-v1`; la pagina utilizza il progetto `homelywood-staging`.
- Aggiornato `index.html`: il menu e le prenotazioni puntano al progetto staging e il riquadro Homelywood ID apre `account.html`.
- Aggiornato `staff.html`: la Kitchen Dashboard punta al progetto staging, non più a `homelywood-digital`.
- Verifica contenuti post-commit: `index.html`, `account.html` e `staff.html` non contengono più il ref del progetto produzione; tutti puntano al ref staging.

Non è ancora stato eseguito un test browser end-to-end né pubblicato un deploy Pages separato. La Kitchen Dashboard mantiene per ora il controllo ruoli kitchen/manager; non è ancora l'hub multi-ruolo definitivo.


## Allineamento Kitchen Dashboard — 2 dicembre 2026

Interventi completati sul solo branch `staging/role-experience-v1` e sul solo progetto Supabase `homelywood-staging`:

- La struttura HTML, il CSS e il linguaggio visivo della Kitchen Dashboard sono rimasti invariati rispetto alla versione `menu-v14-preview`. Sono stati mantenuti banner ambra, campanella animata, card lampeggiante, toggle audio e suono a due note.
- La dashboard legge ora entrambi i flussi:
  - `customer_orders` + `customer_order_items` per asporto e consegna;
  - `orders` + `order_items` per le comande `dine_in` create dalla sala.
- Le comande dei due flussi vengono normalizzate nella stessa lista, ordinate per data e con dettagli/varianti.
- Gli stati vengono aggiornati tramite le RPC già presenti e protette:
  - `staff_update_customer_order_status`;
  - `staff_update_table_order_status`.
  Non vengono eseguiti UPDATE diretti dalle schermate e non viene chiamato Bacco.
- Il pulsante locale `PRESA VISIONE` chiude l'evidenza della nuova comanda su quella sessione senza cambiare lo stato persistente dell'ordine.
- La dashboard si iscrive a Supabase Realtime per le quattro tabelle ordini/articoli. È mantenuto un controllo periodico di recupero ogni 5 secondi.
- La migrazione staging `20261202_kitchen_orders_realtime` aggiunge le quattro tabelle alla publication `supabase_realtime`; le policy RLS esistenti continuano a limitare le righe leggibili.
- Homelywood ID ora instrada il ruolo `kitchen` verso `staff.html`; `manager` e gli account con flag manager/admin verso `manager-preview.html`. I ruoli `waiter`, `cashier` e `delivery` vengono riconosciuti ma restano in attesa delle rispettive dashboard operative.
- La pagina Manager utilizza il medesimo ingresso Homelywood ID (`account.html`).

### Verifiche eseguite

- Parsing sintattico JavaScript: OK per `staff.html`, `account.html` e `manager-preview.html`.
- Confronto CSS `staff.html` con `menu-v14-preview`: identico.
- Verifica SQL publication: tutte e quattro le tabelle sono presenti in `supabase_realtime`.
- Verifica migrazioni: `20261202_kitchen_orders_realtime` registrata nel progetto staging.
- Le RPC di avanzamento stato sono eseguibili da `authenticated` e non da `anon`; i controlli di ruolo sono eseguiti nel corpo delle funzioni.

### Limiti ancora aperti

- È presente un solo profilo staging: `role=customer`, `active=true`, `is_admin=true`. Non sono presenti profili con ruolo operativo `kitchen`, `waiter`, `cashier`, `manager` o `delivery`; non è quindi possibile completare un test end-to-end della cucina con un’identità operativa dedicata.
- Non è stato eseguito un test browser automatizzato né pubblicato un deploy GitHub Pages separato per questo branch.
- I warning Supabase preesistenti relativi a funzioni `SECURITY DEFINER` e policy permissive multiple restano da sottoporre a revisione dedicata; non sono stati modificati in questa attività.
- Nessun merge, nessuna modifica a produzione, nessuna chiamata a Bacco, stampa o pagamento reale.


## Collaudo database cucina — 2 dicembre 2026

Eseguito su `homelywood-staging` con fixture temporanee e transazione esplicitamente annullata (`ROLLBACK`):

- Profilo tecnico temporaneamente portato a `role=kitchen` solo all'interno della transazione; nessuna modifica persistente al profilo.
- Inserita una comanda fittizia `dine_in` con un articolo e opzione selezionata.
- Inserito un ordine cliente fittizio `takeaway` con un articolo e variante.
- Simulato il contesto JWT autenticato e verificato accesso RLS:
  - `orders`: 1 riga visibile;
  - `order_items`: 1 riga visibile;
  - `customer_orders`: 1 riga visibile;
  - `customer_order_items`: 1 riga visibile.
- Eseguite entrambe le RPC per la sequenza `accepted → preparing → ready`; entrambe le comande hanno raggiunto `ready`.
- Verificato che il profilo customer non soddisfa `has_kitchen_role()`; il flag admin continua invece a soddisfare `is_homelywood_manager()`.
- Verifica post-test: profilo ripristinato a `role=customer`, `active=true`; zero ordini fittizi residui in entrambe le tabelle.

### Limiti del collaudo

- Non è stato creato un nuovo utente Auth: gli strumenti disponibili in questa sessione non espongono l'operazione amministrativa Supabase Auth per creare/invitare utenti. Nessuna password o credenziale è stata inventata o salvata.
- Non è stato possibile aprire la dashboard in un browser autenticato, quindi non sono certificati il rendering effettivo, il trigger sonoro su dispositivo, la ricezione Realtime dal browser o il flusso di login reale.
- Il controllo audio è stato verificato solo a livello di codice e sintassi; richiede una prova browser su dispositivo con audio abilitato e un'interazione iniziale dell'utente per sbloccare l'audio del browser.

- Test negativo RPC: con il profilo nel ruolo customer, la chiamata a `staff_update_customer_order_status` è stata rifiutata con `insufficient_privilege` (esito atteso); anche questo test è stato eseguito in transazione annullata.
