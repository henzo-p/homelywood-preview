# Homelywood Digital — Checkpoint v14.4

**Data:** 1 dicembre 2026  
**Repository:** `henzo-p/homelywood-preview`  
**Branch di anteprima:** `menu-v14-preview`  
**Commit congelato:** `2f5a27769a76c0af9e82ed923c7860b617097b96`  
**Branch checkpoint immutabile:** `checkpoint/v14.4-orders-data`

## Stato verificato

- Menu 2027 dinamico da Supabase, categorie/prodotti/varianti e associazioni Bacco.
- Personalizzatore prodotto con prezzi e quantità.
- Carrello con nome, aggiunte formattate e controlli quantità allineati.
- Modifica delle aggiunte dopo l'inserimento nel carrello.
- Tabelle ordini: `customer_orders` e `customer_order_items`.
- Colonne aggiunte a `customer_order_items`: `bacco_product_code` e `selected_options` (JSONB).
- Checkout aggiornato per inviare codice prodotto Bacco, varianti selezionate, quantità e prezzi.
- Migrazione Supabase `customer_order_items_bacco_modifiers` applicata.
- Deploy GitHub Actions run [46566488319](https://github.com/henzo-p/homelywood-preview/actions/runs/46566488319) completato con successo.

## Limiti noti al checkpoint

- Gli ordini vengono registrati in Supabase; non sono ancora inoltrati automaticamente a Bacco.
- Nessun pagamento online attivo.
- Nessun Kitchen Dashboard ancora incluso in questo checkpoint.
- Il branch `main` non è stato modificato né aggiornato.

## Ripristino

Per tornare esattamente a questo stato, usare il branch `checkpoint/v14.4-orders-data` oppure il commit `2f5a27769a76c0af9e82ed923c7860b617097b96`.

## Prossimo sviluppo

Kitchen Dashboard separata, autenticata, con lettura ordini e transizioni di stato protette lato database. Sviluppo isolato sul branch `kitchen-dashboard-v1`.
