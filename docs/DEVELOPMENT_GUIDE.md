# HOMELYWOOD — Guida per lo sviluppo futuro

**Versione:** 1.0  
**Data:** 1 dicembre 2026  
**Scopo:** documento operativo di riferimento per tutte le future attività di sviluppo, test, preview, integrazione e rilascio di Homelywood Digital.

---

## 1. Principi non negoziabili

1. Proteggere sempre il sito pubblico e i dati di produzione.
2. Separare in modo verificabile sviluppo, preview, staging, integrazione e produzione.
3. Non dichiarare una funzione, un test, un deploy o un'approvazione come completati senza evidenza concreta.
4. Prima di ogni intervento verificare repository, branch, commit, ambiente, destinazione e impatto.
5. Una modifica per volta, con test e possibilità di rollback.
6. Mostrare la preview e attendere l'approvazione esplicita prima di integrare una feature.
7. L'approvazione di una preview non equivale all'autorizzazione al merge o al rilascio in produzione.

## 2. Repository e branch di riferimento

### Repository di progetto

- Repository: `henzo-p/homelywood-preview`.
- È il repository nel quale è stata sviluppata e integrata l'ultima base funzionale approvata di Homelywood Digital.
- La PR #1, **Publish Homelywood Digital MVP foundation**, è stata unita in `main` il 30 novembre 2026. Ha collegato le richieste di prenotazione e gli ordini a Supabase, mantenendo il catalogo esistente. Pagamenti online non attivi; ordini e prenotazioni restano richieste in attesa di conferma staff.

### Produzione

- Branch: `main`.
- È il sito pubblico attuale.
- Non modificare `main`, non avviare deploy da branch differenti e non eseguire merge senza autorizzazione esplicita separata.
- Non usare il workflow GitHub Pages di questo repository per pubblicare preview da un branch alternativo: il repository dispone di una sola destinazione Pages e un deploy da un altro branch potrebbe sovrascrivere il sito pubblico.

### Integrazione

- Branch: `menu-v14-preview` nel repository `henzo-p/homelywood-preview`.
- È il branch di integrazione/lavoro, non una preview pubblicata e non un ambiente di produzione.
- Non presumere che i suoi file siano raggiungibili via GitHub Pages.

### Feature development

- Ogni nuova funzionalità deve essere sviluppata su un branch dedicato `feature/...` o, per documentazione, `docs/...`.
- Non sviluppare direttamente su `main`.
- Evitare modifiche dirette a `menu-v14-preview` per funzionalità non ancora approvate.

### Preview indipendente

- Deve avere una destinazione separata e verificata, incapace di sovrascrivere la produzione.
- Prima di usare un repository Pages alternativo, verificare contenuti, configurazione, URL, workflow e aggiornamento effettivo.
- Ogni preview deve essere identificata chiaramente da branch e SHA del commit.
- Utilizzare esclusivamente Supabase staging.
- Non fornire link finché il deploy e l'accessibilità della pagina non sono stati verificati realmente.

## 3. Protocollo di sviluppo e approvazione

1. **Verifica iniziale:** controllare repository, branch, commit SHA, workflow, destinazione Pages e ambiente database.
2. **Pianificazione:** definire ambito della modifica, file coinvolti, dipendenze, rischi e test necessari.
3. **Sviluppo isolato:** creare/usare un branch `feature/...` o `docs/...`; non toccare produzione.
4. **Controllo tecnico:** esaminare diff, configurazioni, segreti, autorizzazioni e regressioni.
5. **Preview:** pubblicare su destinazione indipendente, identificando commit e limiti funzionali.
6. **Test:** verificare desktop e mobile, link, asset, autenticazione, ruoli, permessi, flussi, errori e persistenza quando applicabile.
7. **Presentazione:** comunicare cosa è cambiato, cosa funziona davvero, cosa è ancora placeholder e cosa non è stato testato.
8. **Approvazione:** attendere un OK esplicito sulla preview.
9. **Integrazione:** solo dopo approvazione, preparare/aggiornare una PR verso `menu-v14-preview`; controllare diff e CI. Il merge nella branch di integrazione richiede autorizzazione esplicita se non già concessa.
10. **Produzione:** il rilascio da `menu-v14-preview` a `main` richiede un ulteriore OK esplicito e separato.

Un messaggio come “continua” autorizza il passo operativo appena concordato, non ogni passaggio successivo né il rilascio in produzione.

## 4. Database e sicurezza

### Supabase

- **Staging:** progetto `homelywood-staging`, ref `osilbdyogneeeaeaudns`, regione `eu-west-1`.
- **Produzione:** progetto `homelywood-digital`, ref `zycjsrdarogtbuxodncr`.
- Usare staging per sviluppo e test.
- Non eseguire modifiche a produzione senza autorizzazione esplicita, backup verificato e piano di rollback.
- Non inserire mai `service_role`, secret key o altre credenziali privilegiate nel browser o nel repository.
- L'autorizzazione deve essere verificata lato server/database tramite sessione autenticata e RLS/RPC sicure; non fidarsi di `user_metadata` per assegnare privilegi.
- Tutte le tabelle esposte devono avere RLS e policy coerenti con il principio del minimo privilegio.
- Verificare sempre le policy SELECT/UPDATE, gli effetti delle funzioni `SECURITY DEFINER`, `search_path`, ACL e privilegi `PUBLIC`/`anon`.
- Prima della produzione eseguire e analizzare i Security Advisor e Performance Advisor; non ignorare warning non compresi.
- Per modifiche iterative allo schema preferire SQL controllato e verificabile secondo le procedure Supabase correnti; usare migration versionate per il rilascio, senza applicazioni improvvisate.

### Ruoli e accessi

- `profiles.role` rappresenta il ruolo operativo singolo: `waiter`, `cashier`, `manager`, `delivery`, `kitchen`, `customer`.
- `is_manager` e `is_admin` sono flag indipendenti dal ruolo operativo.
- L'Admin può abilitare/revocare il privilegio Manager a un membro dello staff.
- Essere staff non concede automaticamente accesso ai dati dei clienti.
- Le operazioni di assegnazione/revoca dei privilegi devono essere autorizzate lato database e registrate in audit.
- L'account amministratore designato è abilitato solo nel progetto staging; non modificare password o credenziali senza richiesta.
- La logica di protezione dei flag manager/admin e il trigger che usa `app.allow_management_flag_change` richiedono revisione di sicurezza prima di qualsiasi rilascio in produzione.

## 5. Architettura funzionale Homelywood

- Bacco DYLOG rimane la fonte autorevole per prodotti, prezzi, varianti, tavoli, conti e dati operativi del POS.
- Supabase gestisce identità clienti, Homelywood ID, consensi, ordini digitali, prenotazioni, Wallet/Loyalty e funzionalità applicative che non devono duplicare la verità del menu Bacco.
- Il frontend/PWA presenta i dati e i flussi, ma non deve diventare una seconda fonte indipendente per prezzi e catalogo.
- Ogni integrazione con Bacco deve essere documentata, testata e progettata per evitare effetti collaterali sulle operazioni del POS.

## 6. Stato funzionale noto al 1 dicembre 2026

### Base MVP approvata

- La base funzionale approvata è quella integrata tramite PR #1 in `main`.
- Le successive PR #2–#6 risultano draft e non unite al momento della stesura: Kitchen Dashboard, Magazzino, Operatore di sala, Area Sala e Homelywood ID non devono essere trattate come funzionalità approvate o operative solo perché presenti in branch o preview.

### Area cliente

- `account-preview.html` è una preview dell'area personale collegata all'autenticazione Supabase staging.
- Mostra dati profilo e Homelywood ID.
- Wallet, punti, premi, ordini, prenotazioni e alcune preferenze/consensi sono ancora in parte placeholder: non presentarli come funzionalità operative finché non collegati e testati.

### Dashboard Manager

- `manager-preview.html` è stata aggiornata per usare Supabase staging.
- Login tramite `signInWithPassword` e verifica dei privilegi tramite RPC.
- Manager: directory clienti e indicatori; Admin: anche elenco staff e assegnazione/revoca del privilegio Manager.
- RPC previste: `is_homelywood_manager`, `is_homelywood_admin`, `manager_list_customers`, `admin_list_staff`, `set_staff_manager`.
- La pagina non è da considerare testata finché non viene aperta nella preview indipendente e verificata con account reali di staging.
- Il link GitHub Pages precedentemente condiviso ha restituito 404: non riutilizzarlo come link funzionante senza nuovo deploy e verifica.

### Design

- Mantenere il design della PWA Homelywood v14.
- Palette scura/antracite con oro/ambra.
- Tipografia Barlow per testi e Bebas Neue per titoli/numeri.
- Stile rustico moderno, identità “THE MOUNTAIN STAGE”.
- Approccio mobile-first.
- Area cliente semplice, chiara e accogliente; dashboard Manager più densa e operativa.
- Non introdurre un linguaggio grafico separato: ogni modifica deve apparire coerente con la PWA esistente.

## 7. Regole per test e comunicazione

- Distinguere sempre dati reali di staging, dati demo e placeholder.
- Non dire “online” senza verificare il deploy e aprire l'URL effettivo.
- Non dire “testato” se il test non è stato eseguito.
- Non dire “completato” se esistono passaggi bloccanti o verifiche mancanti.
- In caso di errore, individuare la causa prima di proporre un nuovo tentativo.
- Conservare SHA, branch, run ID, log e risultato dei controlli pertinenti.
- Prima di modifiche database: controllare ambiente, backup, query, impatto e rollback.
- Prima di modifiche frontend: controllare diff, dipendenze, asset, configurazioni e assenza di segreti.

## 8. Checklist prima di ogni intervento

- [ ] Repository e progetto corretti.
- [ ] Branch corretto e non protetto/di produzione.
- [ ] Commit SHA iniziale annotato.
- [ ] Ambiente Supabase identificato (staging o produzione).
- [ ] Destinazione preview verificata e indipendente dalla produzione.
- [ ] Nessun secret/service_role nel client o nel repository.
- [ ] Diff limitato all'ambito autorizzato.
- [ ] Backup e rollback predisposti se si modifica il database.
- [ ] Test previsti eseguiti e risultati documentati.
- [ ] Preview presentata con limiti dichiarati.
- [ ] Approvazione esplicita ricevuta prima dell'integrazione.
- [ ] Autorizzazione separata ricevuta prima del rilascio in produzione.

---

**Regola conclusiva:** in caso di dubbio fermarsi, verificare e chiedere conferma. La continuità del servizio pubblico, la sicurezza dei dati e la tracciabilità delle modifiche hanno priorità sulla velocità di sviluppo.

## 9. Autenticazione unica e instradamento per ruolo

- Homelywood utilizza un solo punto di accesso per clienti, staff, Manager e Admin.
- L'autenticazione è gestita da Supabase Auth; dopo il login l'applicazione legge i privilegi dal profilo Supabase.
- Il routing non si basa sull'indirizzo email, su `user_metadata` o su valori controllabili dal browser.
- Il cliente accede alla propria Area Personale Homelywood ID.
- Manager e Admin accedono alla Dashboard Manager; le funzioni Admin aggiuntive sono mostrate solo agli Admin.
- Lo staff mantiene il proprio ruolo operativo (waiter, cashier, kitchen, delivery o altro ruolo configurato) e non ottiene automaticamente accesso ai dati dei clienti.
- Le pagine riservate non devono contenere un secondo form di login: se manca una sessione, rimandano al login unico; se la sessione esiste, verificano nuovamente i permessi lato server/database.
- Nascondere una sezione nell'interfaccia non sostituisce RLS e controlli server-side.
- La sessione deve essere condivisa tra le pagine dello stesso origin e dello stesso progetto Supabase.
- Le console operative per i singoli ruoli staff vanno collegate solo quando i rispettivi moduli sono stati approvati e verificati. Fino ad allora lo staff autenticato non deve essere mostrato come cliente né ottenere accesso alla Dashboard Manager.
- Le preview correnti usano `account-preview.html` come login unico e `manager-preview.html` come area riservata senza autenticazione duplicata.
