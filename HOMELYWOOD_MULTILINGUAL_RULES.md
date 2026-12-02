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
