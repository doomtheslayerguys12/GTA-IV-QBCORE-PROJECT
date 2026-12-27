// Inventory page. The server owns the inventory: this page only shows the state it sends
// and asks for changes (move / use / give). Nothing changes here until the server answers.

const inGame = typeof Events !== "undefined";
const $ = (id) => document.getElementById(id);
const arr = (v) => (Array.isArray(v) ? v : Object.values(v || {}));
const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

let defs = {};
let state = { items: [], slots: 40, maxWeight: 120000, ground: [], groundSlots: 30, equipped: 0 };
let isOpen = false;
let openedAt = 0;
let drag = null; // { kind, slot, x, y, moved, el }

function send(name, args) {
    if (inGame) Events.Call(name, args);
}

function bySlot(list) {
    const m = {};
    arr(list).forEach((it) => (m[it.slot] = it));
    return m;
}

function weightOf(list) {
    return arr(list).reduce((w, it) => w + (defs[it.name]?.weight || 0) * it.amount, 0);
}

const kg = (g) => (g / 1000).toFixed(1);

function amount() {
    const n = parseInt($("amount").value, 10);
    return isNaN(n) || n < 0 ? 0 : n;
}

// ---------------------------------------------------------------------------
// Render
// ---------------------------------------------------------------------------

function render() {
    fill($("playerGrid"), "player", state.slots, bySlot(state.items));
    fill($("groundGrid"), "ground", state.groundSlots, bySlot(state.ground));

    const w = weightOf(state.items);
    $("playerWeight").textContent = `${kg(w)} / ${kg(state.maxWeight)} kg`;
    const bar = $("playerBar");
    bar.style.width = Math.min(100, (w / state.maxWeight) * 100) + "%";
    bar.classList.toggle("full", w / state.maxWeight > 0.9);

    const groundCount = arr(state.ground).length;
    $("groundTitle").textContent = state.groundTitle || "Ground";
    if (state.groundMax) {
        $("groundInfo").textContent = `${kg(weightOf(state.ground))} / ${kg(state.groundMax)} kg`;
    } else {
        $("groundInfo").textContent = groundCount ? `${kg(weightOf(state.ground))} kg` : "Drop items here";
    }
}

function fill(grid, kind, count, map) {
    grid.innerHTML = "";
    for (let s = 1; s <= count; s++) {
        const cell = document.createElement("div");
        cell.className = "slot";
        cell.dataset.kind = kind;
        cell.dataset.slot = s;
        const it = map[s];
        if (it) {
            const d = defs[it.name] || { label: it.name, icon: "❔" };
            cell.classList.add("filled");
            if (kind === "player" && state.equipped === s) cell.classList.add("equipped");
            cell.innerHTML =
                `<span class="icon">${esc(d.icon || "❔")}</span>` +
                (it.name === "cash" ? `<span class="count">$${Number(it.amount).toLocaleString("en-US")}</span>`
                    : it.amount > 1 ? `<span class="count">x${it.amount}</span>` : "") +
                (kind === "player" && state.equipped === s ? `<span class="tag">IN HAND</span>` : "") +
                `<span class="label">${esc(d.label)}</span>`;
        }
        grid.appendChild(cell);
    }
}

function itemAt(kind, slot) {
    return bySlot(kind === "player" ? state.items : state.ground)[slot];
}

// ---------------------------------------------------------------------------
// Tooltip / toast
// ---------------------------------------------------------------------------

function showTooltip(cell, x, y) {
    const it = itemAt(cell.dataset.kind, Number(cell.dataset.slot));
    const tip = $("tooltip");
    if (!it) return hideTooltip();
    const d = defs[it.name] || { label: it.name };
    const info = it.info && !Array.isArray(it.info) ? it.info : {};
    let html = `<div class="t-name">${esc(d.label)}</div>`;
    if (d.description) html += `<div class="t-desc">${esc(d.description)}</div>`;
    html += `<div class="t-row">Amount: ${it.amount} · Weight: ${kg((d.weight || 0) * it.amount)} kg</div>`;
    if (d.ammo) html += `<div class="t-row">Ammo: ${esc(defs[d.ammo]?.label || d.ammo)}</div>`;
    if (info.serial) html += `<div class="t-row">Serial: ${esc(info.serial)}</div>`;
    if (d.card && info.firstname) {
        html += `<div class="t-row">Name: ${esc(info.firstname)} ${esc(info.lastname || "")}</div>`;
        html += `<div class="t-row">Nationality: ${esc(info.nationality || "Unknown")}</div>`;
        html += `<div class="t-row">Use = show it to people next to you</div>`;
    }
    if (it.name === "company_id" && info.company) {
        html += `<div class="t-row">Company: ${esc(info.company)}</div>`;
        html += `<div class="t-row">Name: ${esc(info.name || "")}</div>`;
        html += `<div class="t-row">Role: ${esc(info.role || "")}</div>`;
        html += `<div class="t-row">Staff ID: ${esc(info.citizenid || "")}</div>`;
    }
    if (it.name === "debit_card" && info.card) {
        html += `<div class="t-row">Card: **** **** **** ${esc(String(info.card).slice(-4))}</div>`;
        html += `<div class="t-row">Holder: ${esc(info.name || "")}</div>`;
    }
    if (it.name === "loan_document" && info.loan) {
        html += `<div class="t-row">Loan #${esc(info.loan)} &middot; ${esc(info.name || "")}</div>`;
        html += `<div class="t-row">Borrowed: $${esc(info.amount)} &middot; To repay: $${esc(info.total)}</div>`;
        html += `<div class="t-row">${esc(info.terms || "")}</div>`;
        html += `<div class="t-row">Accountant: ${esc(info.accountant || "")}</div>`;
    }
    if (d.weapon) html += `<div class="t-row">Use = take out / put away</div>`;
    else if (d.use) html += `<div class="t-row">Use = consume 1</div>`;
    tip.innerHTML = html;
    tip.style.display = "block";
    tip.style.left = Math.min(x + 16, window.innerWidth - 280) + "px";
    tip.style.top = Math.min(y + 16, window.innerHeight - tip.offsetHeight - 10) + "px";
}

function hideTooltip() {
    $("tooltip").style.display = "none";
}

let toastTimer = null;
function toast(text) {
    const t = $("toast");
    t.textContent = text;
    t.classList.add("show");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => t.classList.remove("show"), 2500);
}

// ---------------------------------------------------------------------------
// ID card
// ---------------------------------------------------------------------------

const CARD_SECONDS = 6;
let cardTimer = null;

function formatDate(s) {
    const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s || "");
    return m ? `${m[3]}/${m[2]}/${m[1]}` : s || "-";
}

function showIdCard(data, fromOther) {
    const c = data.card || {};
    $("idFirst").textContent = c.firstname || "-";
    $("idLast").textContent = c.lastname || "-";
    $("idDob").textContent = formatDate(c.birthdate);
    $("idSex").textContent = c.gender === "female" ? "F" : c.gender === "male" ? "M" : "-";
    $("idNation").textContent = c.nationality || "Unknown";
    $("idCitizen").textContent = c.citizenid || "-";
    const by = $("idShownBy");
    by.textContent = fromOther ? `${data.by || "Someone"} shows you their ID` : "";
    by.classList.toggle("on", !!fromOther);

    if (!isOpen) document.body.classList.add("card-only");
    $("idcard").classList.add("show");
    clearTimeout(cardTimer);
    cardTimer = setTimeout(hideIdCard, CARD_SECONDS * 1000);
}

function hideIdCard() {
    clearTimeout(cardTimer);
    $("idcard").classList.remove("show");
    setTimeout(() => {
        if ($("idcard").classList.contains("show")) return; // a new card came in meanwhile
        document.body.classList.remove("card-only");
        if (!isOpen) send("qb-core:inventory:cardDone", []);
    }, 300);
}

// ---------------------------------------------------------------------------
// Actions
// ---------------------------------------------------------------------------

function move(fromKind, fromSlot, toKind, toSlot) {
    send("qb-core:inventory:move", [fromKind, fromSlot, toKind, toSlot, amount()]);
}

function use(slot) {
    send("qb-core:inventory:use", [slot]);
}

function give(slot) {
    send("qb-core:inventory:give", [slot, amount()]);
}

// Right-click: send to the other side (onto the same item if it stacks, else the first free slot)
function quickMove(kind, slot) {
    const it = itemAt(kind, slot);
    if (!it) return;
    const toKind = kind === "player" ? "ground" : "player";
    const toList = toKind === "player" ? state.items : state.ground;
    const toCount = toKind === "player" ? state.slots : state.groundSlots;
    const map = bySlot(toList);
    const d = defs[it.name] || {};
    let target = null;
    if (!d.unique) {
        const same = arr(toList).find((x) => x.name === it.name);
        if (same) target = same.slot;
    }
    if (target === null) {
        for (let s = 1; s <= toCount; s++) if (!map[s]) { target = s; break; }
    }
    if (target === null) return toast("No free slot");
    move(kind, slot, toKind, target);
}

// ---------------------------------------------------------------------------
// Mouse: drag & drop
// ---------------------------------------------------------------------------

function dropTargetAt(x, y) {
    const el = document.elementFromPoint(x, y);
    return el ? el.closest(".slot, .zone") : null;
}

let lastTarget = null;
function markTarget(el) {
    if (lastTarget && lastTarget !== el) lastTarget.classList.remove("target");
    if (el) el.classList.add("target");
    lastTarget = el;
}

document.addEventListener("mousedown", (e) => {
    if (e.button !== 0) return;
    const cell = e.target.closest(".slot.filled");
    if (!cell) return;
    drag = { kind: cell.dataset.kind, slot: Number(cell.dataset.slot), x: e.clientX, y: e.clientY, moved: false, el: cell };
});

document.addEventListener("mousemove", (e) => {
    if (drag) {
        if (!drag.moved && Math.hypot(e.clientX - drag.x, e.clientY - drag.y) > 5) {
            drag.moved = true;
            hideTooltip();
            const it = itemAt(drag.kind, drag.slot);
            const ghost = $("ghost");
            ghost.textContent = (it && defs[it.name]?.icon) || "❔";
            ghost.style.display = "block";
            drag.el.classList.add("dragging");
        }
        if (drag.moved) {
            const ghost = $("ghost");
            ghost.style.left = e.clientX - 35 + "px";
            ghost.style.top = e.clientY - 35 + "px";
            markTarget(dropTargetAt(e.clientX, e.clientY));
        }
        return;
    }
    const cell = e.target.closest(".slot.filled");
    if (cell) showTooltip(cell, e.clientX, e.clientY);
    else hideTooltip();
});

document.addEventListener("mouseup", (e) => {
    if (!drag) return;
    const d = drag;
    drag = null;
    $("ghost").style.display = "none";
    d.el.classList.remove("dragging");
    markTarget(null);
    if (!d.moved) return;

    const target = dropTargetAt(e.clientX, e.clientY);
    if (!target) return;
    if (target.classList.contains("zone")) {
        if (d.kind !== "player") return toast("Pick it up first");
        if (target.dataset.zone === "use") use(d.slot);
        else if (target.dataset.zone === "give") give(d.slot);
        return;
    }
    move(d.kind, d.slot, target.dataset.kind, Number(target.dataset.slot));
});

document.addEventListener("dblclick", (e) => {
    const cell = e.target.closest(".slot.filled");
    if (cell && cell.dataset.kind === "player") use(Number(cell.dataset.slot));
});

document.addEventListener("contextmenu", (e) => {
    e.preventDefault();
    const cell = e.target.closest(".slot.filled");
    if (cell) quickMove(cell.dataset.kind, Number(cell.dataset.slot));
});

// ---------------------------------------------------------------------------
// Keys
// ---------------------------------------------------------------------------

document.addEventListener("keydown", (e) => {
    if (!isOpen) return;
    const typing = e.target.tagName === "INPUT";
    // ignore key-repeat and the I press that opened the inventory
    if (e.repeat || Date.now() - openedAt < 400) return;
    if (e.key === "Escape" || (!typing && (e.key === "i" || e.key === "I" || e.key === "Tab"))) {
        e.preventDefault();
        send("qb-core:inventory:close", []);
    }
});

// ---------------------------------------------------------------------------
// Events from Lua
// ---------------------------------------------------------------------------

if (inGame) {
    Events.Subscribe("init", (json) => {
        try { defs = JSON.parse(json) || {}; } catch (e) { defs = {}; }
        render();
    });

    Events.Subscribe("open", () => {
        isOpen = true;
        openedAt = Date.now();
        $("amount").value = 0;
        document.body.classList.remove("card-only");
        document.body.classList.add("open");
        render();
    });

    Events.Subscribe("closed", () => {
        isOpen = false;
        // Lua hides the page on close, so drop any ID card that was showing
        clearTimeout(cardTimer);
        $("idcard").classList.remove("show");
        document.body.classList.remove("card-only");
        drag = null;
        $("ghost").style.display = "none";
        hideTooltip();
        document.body.classList.remove("open");
    });

    Events.Subscribe("state", (json) => {
        try {
            const s = JSON.parse(json);
            state = {
                items: arr(s.items),
                slots: s.slots || 40,
                maxWeight: s.maxWeight || 120000,
                ground: arr(s.ground),
                groundSlots: s.groundSlots || 30,
                groundTitle: s.groundTitle || "",
                groundMax: s.groundMax || 0,
                equipped: s.equipped || 0,
            };
            render();
        } catch (e) {}
    });

    Events.Subscribe("notify", (text) => toast(text));

    Events.Subscribe("idcard", (json, fromOther) => {
        try { showIdCard(JSON.parse(json), fromOther); } catch (e) {}
    });
} else {
    // opened in a normal browser: show some sample items for styling
    defs = { water: { label: "Water Bottle", icon: "💧", weight: 500 }, weapon_pistol: { label: "Pistol", icon: "🔫", weight: 1000, unique: true } };
    state.items = [{ slot: 1, name: "water", amount: 3 }, { slot: 2, name: "weapon_pistol", amount: 1, info: { serial: "AB12CD34" } }];
    state.equipped = 2;
    isOpen = true;
    document.body.classList.add("open");
    render();
}
