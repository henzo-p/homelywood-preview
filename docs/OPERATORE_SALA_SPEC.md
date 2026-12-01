# Specifica — Operatore di sala

## Obiettivo
Introdurre un'area dedicata agli operatori di sala, mantenendo separati il lavoro sul Magazzino (PR #3) e il ramo operativo `menu-v14-preview`.

## Ruolo
Usare il ruolo applicativo già previsto `waiter`, presentato nell'interfaccia come **Operatore di sala**. Non introdurre un nuovo valore di ruolo nel database se quello esistente è sufficiente.

## Permessi confermati

| Funzione | Permesso |
|---|---|
| Visualizzare tutti i tavoli | Sì |
| Visualizzare conti e comande dei tavoli | Sì |
| Inserire ordini e aggiungere articoli | Sì |
| Modificare gli articoli prima dell'invio | Sì |
| Incassare e chiudere il conto | Sì |
| Annullare un prodotto indicando una motivazione | Sì, motivazione obbligatoria |
| Rimborsare pagamenti | Non autorizzato in questa configurazione |
| Riaprire conti chiusi | Non autorizzato in questa configurazione |
| Modificare prezzi/menu e impostazioni | No |
| Gestire il magazzino | No |
| Gestire utenti e ruoli | No |
| Consultare il registro completo di audit | No, riservato al Manager |

## Audit log obbligatorio
Ogni azione effettuata dall'operatore deve produrre un evento registrato lato server. Il client non deve poter modificare o cancellare gli eventi.

Campi minimi:
- identificativo evento;
- data/ora server;
- identificativo utente e ruolo al momento dell'azione;
- tipo di azione;
- tavolo e conto interessati;
- articolo e quantità, quando applicabile;
- importo e metodo di pagamento, quando applicabile;
- motivazione obbligatoria per annullamenti;
- esito dell'operazione;
- riferimento alla transazione o all'ordine collegato, se disponibile.

Eventi da tracciare almeno:
- accesso/uscita dall'area operativa;
- apertura conto;
- inserimento e modifica articoli/quantità/note;
- invio ordine;
- annullamento articolo con motivazione;
- applicazione sconti o rettifiche, se abilitate in futuro;
- avvio ed esito del pagamento;
- chiusura conto;
- errori e tentativi di operazioni non autorizzate.

## Consultazione Manager
Il Manager può consultare il registro completo con filtri per intervallo data/ora, operatore, tavolo, conto, tipo di azione ed esito. Il registro deve essere consultabile ma non modificabile dall'interfaccia.

## Vincoli di sicurezza e integrazione
- I permessi devono essere applicati lato database/server (RLS o funzioni server), non solo nascondendo pulsanti.
- La registrazione dell'evento deve essere atomica con l'operazione critica quando tecnicamente possibile; un pagamento non va marcato come concluso se la registrazione o la conferma del provider fallisce.
- Non simulare pagamenti né invii a Bacco: integrare i flussi reali solo dopo aver verificato le API e il comportamento attuale.
- Bacco resta la fonte autorevole per menu e prezzi; nessuna scrittura diretta non verificata nel database Bacco.
- Nessuna modifica a `menu-v14-preview`, nessun merge e nessuna modifica alle tabelle di produzione in questa fase.

## Strategia di rilascio
Sviluppo su questo branch dedicato, anteprima separata, test dei permessi e dell'audit, revisione dell'utente e solo successivamente eventuale integrazione.
