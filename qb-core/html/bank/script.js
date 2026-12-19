// Bank / ATM screen. The server does all the money checks; this page only shows and asks.

const inGame = typeof Events !== "undefined";
const $ = (id) => document.getElementById(id);
const arr = (v) => (Array.isArray(v) ? v : Object.values(v || {}));
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const money = (n) => (n < 0 ? "-$" : "$") + Math.abs(Math.floor(n)).toLocaleString("en-US");

let state = { kind: "bank", balance: 0, cash: 0, history: [] };
let isOpen = false;
let openedAt = 0;
let busy = false;

function send(name, args) {
    if (inGame) Events.Call(name, args);
}

function showTab(tab) {
    document.querySelectorAll("#tabs button").forEach((b) => b.classList.toggle("active", b.dataset.tab === tab));
    document.querySelectorAll(".tab").forEach((t) => t.classList.toggle("hidden", t.id !== "tab-" + tab));
}

function setMessage(text, ok) {
    const m = $("message");
    m.textContent = text || "";
    m.className = "message" + (text ? (ok ? " ok" : " err") : "");
}

function fmtTime(ts) {
    const d = new Date(ts * 1000);
    return `${d.getMonth() + 1}/${d.getDate()} ${d.toTimeString().slice(0, 5)}`;
}

function render() {
    document.body.classList.toggle("atm", state.kind === "atm");
    $("place").textContent = state.label || (state.kind === "atm" ? "ATM" : "Bank");
    $("accName").textContent = state.name || "-";
    $("accNumber").textContent = state.citizenid || "-";
    $("balance").textContent = money(state.balance || 0);
    $("cash").textContent = money(state.cash || 0);

    const list = arr(state.history);
    $("history").innerHTML = list.length ? list.map((h) => `
        <div class="h-row">
            <div><div class="h-desc">${esc(h.description)}</div><div class="h-time">${fmtTime(h.created_at)}</div></div>
            <div><div class="h-amount ${h.amount >= 0 ? "plus" : "minus"}">${h.amount >= 0 ? "+" : ""}${money(h.amount)}</div>
            <div class="h-bal">Balance ${money(h.balance)}</div></div>
        </div>`).join("") : `<div class="empty">No transactions yet</div>`;
}

function setBusy(value) {
    busy = value;
    document.querySelectorAll(".go").forEach((b) => (b.disabled = value));
}

function doAction(action) {
    if (busy) return;
    const amount = parseInt($(action + "Amount").value, 10);
    if (!amount || amount < 1) return setMessage("Enter an amount", false);
    let to = "", note = "";
    if (action === "transfer") {
        to = $("transferTo").value.trim().toUpperCase();
        note = $("transferNote").value.trim();
        if (!to) return setMessage("Enter the citizen ID to send to", false);
    }
    setBusy(true);
    setMessage("Processing...", true);
    send("qb-core:bank:action", [action, amount, to, note]);
    setTimeout(() => { if (busy) { setBusy(false); setMessage("No answer from the bank, try again", false); } }, 8000);
}

// ---------- Clicks ----------

document.querySelectorAll("#tabs button").forEach((b) => (b.onclick = () => { showTab(b.dataset.tab); setMessage(""); }));

document.querySelectorAll(".quick").forEach((q) => {
    q.querySelectorAll("button").forEach((b) => {
        b.onclick = () => {
            const input = $(q.dataset.for + "Amount");
            input.value = b.dataset.amount === "all" ? Math.floor(state.cash || 0) : b.dataset.amount;
        };
    });
});

document.querySelectorAll("[data-do]").forEach((b) => (b.onclick = () => doAction(b.dataset.do)));

$("closeBtn").onclick = () => send("qb-core:bank:close", []);

document.addEventListener("keydown", (e) => {
    if (!isOpen || e.repeat || Date.now() - openedAt < 400) return;
    if (e.key === "Escape") {
        e.preventDefault();
        send("qb-core:bank:close", []);
    } else if (e.key === "Enter" && e.target.tagName === "INPUT") {
        const tab = document.querySelector(".tab:not(.hidden)");
        const btn = tab && tab.querySelector("[data-do]");
        if (btn) doAction(btn.dataset.do);
    }
});

// ---------- Events from Lua ----------

if (inGame) {
    Events.Subscribe("open", (kind, label) => {
        isOpen = true;
        openedAt = Date.now();
        state = { kind, label, balance: 0, cash: 0, history: [] };
        ["withdrawAmount", "depositAmount", "transferAmount", "transferTo", "transferNote"].forEach((id) => ($(id).value = ""));
        setMessage("Loading...", true);
        setBusy(false);
        showTab("withdraw");
        render();
        document.body.classList.add("open");
    });

    Events.Subscribe("state", (json) => {
        try { state = JSON.parse(json); } catch (e) { return; }
        setBusy(false);
        setMessage(state.message || "", state.ok);
        if (state.ok) ["withdrawAmount", "depositAmount", "transferAmount", "transferNote"].forEach((id) => ($(id).value = ""));
        render();
    });

    Events.Subscribe("closed", () => {
        isOpen = false;
        document.body.classList.remove("open");
    });
} else {
    isOpen = true;
    state = {
        kind: "bank", label: "Test Bank", name: "John Doe", citizenid: "ABC12345", balance: 5000, cash: 500,
        history: [{ description: "Welcome to Liberty City", amount: 5000, balance: 5000, created_at: Date.now() / 1000 }],
    };
    document.body.classList.add("open");
    render();
}
