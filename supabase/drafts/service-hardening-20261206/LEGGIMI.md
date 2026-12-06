# Homelywood: correzioni di servizio, fasi 1 e 2
Candidato cumulativo non pubblicato. Ripartire dai sorgenti aggiornati di Homelywood e confrontare lo schema prima del rilascio. Conservare tutti gli asset e i file che non sono presenti nel candidato; le migrazioni non inizializzano il database.

- `01_chiusura_e_recupero.sql`: chiusura solo a saldo zero e con il servizio delle voci pronte confermato in Sala. Recupero da Admin abilitato di una riserva già incassata, con conferma e riferimento della ricevuta originale. Nessuna chiamata a Bacco/POS.
- `02_comande_dopo_parziale.sql`: abilita aggiunte da QR e comanda Sala dopo un parziale confermato, senza ripartire le somme già attribuite. Non sblocca storni/rimborso, modifiche ai coperti o riassegnazioni dopo incasso. Blocca nuove comande durante una riserva, una divisione alla romana, una riconciliazione necessaria o dopo il saldo integrale. Se non c’è un coperto libero, Sala può approvare senza assegnare.
- Applicare in quest’ordine in ambiente di prova, con `web/` applicato alla versione corrispondente. Non ripetere la prima migrazione se già applicata. Non serve cambiare stampanti o Bacco.
- Ripristino: prima `rollback_02.sql`, poi, se richiesto, `rollback_01.sql`, e ripristino delle pagine web precedenti. Il ripristino blocca nuovi ordini post-incasso senza toccare ordini, incassi e ripartizioni già registrati. I dati di audit e la ripartizione contabile di Fase 2 restano.
- Test locali: Node 22+, installare le dipendenze in questa cartella e lanciare `npm test`. I test usano un database in memoria, non il sito né il POS. Riprovare su due postazioni fisiche e una rete di staging prima del rilascio.

## Fase 3: storno dalle consumazioni
- Dopo le prime due migrazioni applicare `03_storno_consumazioni.sql` e usare tutte le pagine e i due nuovi asset del pacchetto nella stessa preview.
- Sala: «Storna 1» o «Storna riga», motivo, anteprima dell'importo con eventuali aggiunte e conferma. Se si perde la risposta, «Verifica storno» ripete lo stesso riferimento. Il conto usa la quantità netta.
- Cucina e Bar: «Storni da confermare», con quantità, motivo e presa visione per reparto. Lo storno totale non fa avanzare una comanda già pronta al servizio. Per una riga pronta ma non servita, solo Gestore con nota. Dopo il servizio o dopo un incasso, la correzione rapida resta bloccata. Non si presume un abbinamento tra due SKU indipendenti.
- Prima della produzione, provare nella preview operativa il passaggio Sala → Cucina/Bar e incrociare il riepilogo di Cassa. Nessuna chiamata POS, scontrino o stampa Bacco è inclusa.
- Se occorre ritirare Fase 3, si può chiudere l'accesso a nuovi storni conservando storico e quantità nette. Prima di ritirare anche le viste reparti, smaltire gli avvisi di storno in attesa; le funzioni di presa visione sono conservate da `rollback_03.sql`. Per rollback cumulativo, iniziare dalla fase più recente.

Usare questo pacchetto in sostituzione del precedente candidato Fasi 1 e 2: include il controllo QR anonimo aggiornato e un test dedicato.
