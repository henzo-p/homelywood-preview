# Homelywood Digital — MVP

## Stato di partenza
- Frontend statico mobile-first in `index.html`, CSS in `assets/style.css`, asset grafici in `assets/`.
- Catalogo incorporato nel JavaScript del frontend.
- Carrello, ordini e prenotazioni sono attualmente salvati in `localStorage`: sono visibili solo nel browser/dispositivo che li ha creati.
- La conferma mostrata al cliente è esplicitamente demo; non esiste invio a Bacco o a un gateway di pagamento.
- La Borsa della Birra usa prezzi e oscillazioni simulate lato client.

## Obiettivo MVP
1. Conservare il frontend e l'identità grafica esistenti.
2. Rendere ordini e prenotazioni persistenti su un backend condiviso.
3. Aggiungere un pannello staff protetto per visualizzare e aggiornare lo stato degli ordini.
4. Separare gli stati applicativi dalla trasmissione a Bacco: finché il bridge non è verificato, mostrare `Ricevuto — da verificare`, senza dichiarare l'invio in cucina.
5. Non attivare pagamenti online reali nell'MVP iniziale.

## Architettura proposta
- Frontend: HTML/CSS/JavaScript esistente, mantenendo GitHub Pages per la preview.
- Backend MVP: Supabase (Postgres, API e Realtime); chiavi pubbliche solo nel frontend, segreti esclusivamente in variabili d'ambiente/server-side.
- Staff: autenticazione obbligatoria e ruoli; nessun accesso anonimo alla dashboard.
- Ordini: record principale + righe ordine con snapshot di nome/prezzo/varianti; validazione server-side dei totali e dei campi.
- Prenotazioni: richiesta con stato iniziale `pending`, conferma manuale dello staff.
- Bacco: integrazione successiva tramite bridge locale Windows, con esito esplicito e audit; mai chiamata direttamente dal browser pubblico.

## Stati ordine iniziali
`received` → `accepted` → `preparing` → `ready` → `completed`
Stati alternativi: `rejected`, `cancelled`, `needs_review`.

## Regole di sicurezza
- Mai inserire service-role key, password o credenziali Bacco nel repository o nel browser.
- RLS attiva su tutte le tabelle esposte.
- Clienti anonimi possono creare ordini/richieste tramite policy o funzione controllata, ma non leggere ordini altrui.
- Solo staff autenticato può leggere tutti gli ordini e cambiarne lo stato.
- Ogni cambio stato registra attore e timestamp.

## Vincoli e decisioni da confermare
- Il repository `main` resta intatto durante lo sviluppo.
- Il backend Supabase richiede un progetto dedicato e configurazione delle chiavi tramite ambiente.
- I prezzi inviati dal browser non sono autorevoli: il backend deve ricostruire/verificare gli importi rispetto al catalogo pubblicato.
- Ordini di birra alla spina restano esclusi dal flusso takeaway/delivery finché non viene definita la regola di servizio.
