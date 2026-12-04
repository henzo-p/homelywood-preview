(() => {
  const pending = new Set(["received", "accepted", "preparing"]);
  const statusLabel = {received: "Ricevuta", accepted: "Accettata", preparing: "In preparazione"};

  window.hwDepartmentActivity = function ({title, canOpen = () => true}) {
    let rows = [];
    let visible = false;
    let fresh = false;
    let rendered = "";

    const button = document.createElement("button");
    button.id = "departmentActivityButton";
    button.className = "hwn-icon department-activity";
    button.type = "button";
    button.hidden = true;
    button.setAttribute("aria-haspopup", "dialog");
    button.setAttribute("aria-controls", "departmentActivityDialog");
    button.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9m-8 12a2 2 0 0 0 4 0"/></svg><span class="department-activity-badge" aria-hidden="true"></span>';
    const badge = button.lastElementChild;
    const dialog = document.createElement("dialog");
    dialog.id = "departmentActivityDialog";
    dialog.setAttribute("aria-labelledby", "departmentActivityTitle");
    dialog.innerHTML = '<header><h2 id="departmentActivityTitle"></h2><button type="button" class="department-activity-close" autofocus>Chiudi</button></header><p role="status"></p><ul></ul>';
    dialog.querySelector("h2").textContent = title;
    dialog.querySelector("button").onclick = () => dialog.close();
    const message = dialog.querySelector("p");
    const list = dialog.querySelector("ul");

    function render() {
      button.hidden = !visible;
      if (!visible) {
        if (dialog.open) dialog.close();
        return;
      }
      const stale = !fresh || !navigator.onLine;
      badge.hidden = !stale && rows.length === 0;
      badge.textContent = stale ? "!" : String(rows.length);
      button.setAttribute("aria-label", title + (stale ? " · coda da aggiornare" : " · " + rows.length + " da lavorare"));
      if (!dialog.open) return;
      const status = stale ? "Coda non disponibile. Attendi il prossimo aggiornamento."
        : rows.length === 0 ? "Nessuna comanda da lavorare." : "";
      if (message.textContent !== status) message.textContent = status;
      const signature = stale ? "" : JSON.stringify(rows);
      if (rendered === signature) return;
      rendered = signature;
      list.replaceChildren();
      if (stale) return;
      for (const row of rows) {
        const li = document.createElement("li");
        const entry = document.createElement("button");
        const description = document.createElement("small");
        entry.type = "button";
        entry.textContent = row.label;
        description.textContent = statusLabel[row.status];
        entry.append(description);
        entry.onclick = () => {
          if (!canOpen()) {
            message.textContent = "Completa l’operazione in corso, poi riapri la comanda.";
            return;
          }
          const target = document.getElementById(row.target);
          if (!target) return;
          dialog.close();
          requestAnimationFrame(() => {
            const current = document.getElementById(row.target);
            current?.focus({preventScroll: true});
            current?.scrollIntoView({block: "start"});
          });
        };
        li.append(entry);
        list.append(li);
      }
    }

    function mount() {
      const menu = document.querySelector(".hwn-menu");
      if (!menu || button.isConnected) return;
      menu.before(button);
      document.body.append(dialog);
    }
    if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", mount, {once: true});
    else mount();
    button.onclick = () => {
      if (!visible || dialog.open) return;
      dialog.showModal();
      render();
    };
    window.addEventListener("offline", () => {
      fresh = false;
      render();
    });

    return {
      update(entries) {
        mount();
        rows = entries.filter(row => pending.has(row.status)).sort((a, b) => a.createdAt.localeCompare(b.createdAt));
        visible = fresh = true;
        render();
      },
      unavailable() {
        mount();
        visible = true;
        fresh = false;
        render();
      },
      hide() {
        rows = [];
        visible = fresh = false;
        list.replaceChildren();
        rendered = "";
        render();
      }
    };
  };
})();
