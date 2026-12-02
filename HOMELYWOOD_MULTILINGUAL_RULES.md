# Homelywood Digital — Regole multilingua approvate

Stato: APPROVATE  
Data: 2 dicembre 2026  
Ambito: interfaccia cliente Homelywood Digital e integrazione Bacco

## 1. Lingue lato cliente
- In questa fase sono disponibili italiano e inglese.
- Le traduzioni riguardano esclusivamente i contenuti visibili al cliente: navigazione, homepage, menu, nomi e descrizioni esposti, allergeni, personalizzazione, carrello, checkout, prenotazioni, conferme ed errori.
- L'inglese deve essere naturale e professionale, con terminologia adatta alla ristorazione e al servizio pub/restaurant.

## 2. Bacco: invariato
- La selezione della lingua cliente non deve modificare la comunicazione con Bacco.
- Non tradurre né modificare codici prodotto, codici variante, identificativi, valori tecnici, payload, contratti API o logica di invio.
- Le etichette operative e i riferimenti originali necessari al gestionale devono rimanere in italiano/originali.
- Le denominazioni mostrate al cliente possono essere tradotte, ma devono restare separate dai valori operativi trasmessi.

## 3. Cucina e sala
- Le comande destinate a cucina e sala restano sempre in italiano, almeno nella fase attuale.
- Nessuna traduzione automatica delle comande è autorizzata.

## 4. Verifiche obbligatorie
- Cambiare lingua deve modificare soltanto la presentazione lato cliente.
- Verificare che prodotti semplici e personalizzabili mantengano nome operativo italiano/originale e codici Bacco.
- Verificare varianti, aggiunte, prezzi, quantità, carrello, checkout e invio ordine.
- Verificare che le richieste di prenotazione e gli errori siano tradotti lato cliente senza alterare i dati inviati al backend.
- Non dichiarare concluso il collaudo Bacco finché non è stato eseguito un test end-to-end reale.

## 5. Vincoli di rilascio
- Lavorare sul branch di staging `feature/customer-menu-v14-integrated-20261202`.
- Non modificare l'ambiente/branch congelato `freeze/workspace-prototype-2026-12-02`.
- Non considerare il solo stato READY di Vercel come prova del corretto funzionamento runtime o dell'integrazione Bacco.

## 6. Verifica UI — 2 dicembre 2026

Checkpoint: `HW-MULTILINGUA-01-UI-SMOKE-PASSED`  
Stato: **verifica interfaccia e contratto payload superata; test end-to-end Bacco ancora aperto**.

### Test eseguiti in browser
- Cambio lingua IT → EN → IT: superato.
- Titolo menu, homepage, categorie, note e allergeni: traduzione verificata.
- Prodotto semplice: nome nel carrello cambia con la lingua selezionata.
- Prodotto personalizzabile (Cheese Burger): configuratore aperto, variante 175g e aggiunta Aubergine/Melanzana selezionabili.
- Cambio lingua con prodotto nel carrello: nome e aggiunte si aggiornano; codice variante e prezzo restano invariati.
- Checkout EN: nome, telefono, indirizzo, orario, note, pagamento, asporto/consegna e pulsante tradotti.
- Prenotazione EN: campi e pulsante tradotti; selettore ospiti verificato da “1 guest” a “12 guests”.
- Nessun errore JavaScript rilevato nei flussi browser provati.
- Script principale validato con `node --check`.

### Verifica del payload senza scritture
Il test ha intercettato e bloccato la chiamata RPC `submit_customer_order` prima che raggiungesse Supabase. Nessun ordine di prova è stato creato.

Con interfaccia EN e IT, i campi operativi osservati sono rimasti uguali:
- `product_name: CHEESE BURGER`
- `bacco_product_code: 2301`
- `bacco_code: 3527`
- `selected_options.label: + MELANZANA`
- `payment_method: Pagamento al ritiro o alla consegna`
- `order_type: takeaway`

La presentazione cliente in inglese mostrava “Cheese Burger” e “+ Aubergine”; in italiano mostrava “Cheese Burger” e “+ MELANZANA”. Il payload ha conservato i valori originali Bacco in entrambe le prove.

### Deploy verificato
- Branch: `feature/customer-menu-v14-integrated-20261202`
- Commit: `8b5334cb7bc4d3aaa5eeee5cb73ddcac5c2d45c0`
- Vercel deployment: `dpl_AEaPTRbvoRwsSrcJPAL7LchxuqCM`
- Stato build: `READY`
- HTTP: `200 OK`

### Limiti ancora aperti
- Non è stato eseguito un invio ordine reale né una prenotazione reale.
- Non è stato verificato l'arrivo della comanda in Bacco, né la stampa cucina/sala.
- Gli allergeni provvisori e le discrepanze già individuate rispetto al PDF/alle schede fornitore restano da verificare prima dell'apertura.
- Il catalogo completo delle varianti va ancora passato in rassegna; il test ha coperto il flusso e alcune opzioni reali, non ogni variante di ogni prodotto.

Il checkpoint certifica quindi il comportamento UI e la conservazione dei valori operativi nel payload intercettato, non l'intera integrazione Bacco in produzione.
