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
