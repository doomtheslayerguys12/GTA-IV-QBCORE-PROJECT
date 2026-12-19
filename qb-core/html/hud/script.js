// Money display: cash always visible top-right, bank appears for a few seconds when something changes.

const $ = (id) => document.getElementById(id);
const fmt = (n) => Math.abs(Math.floor(n)).toLocaleString("en-US");

let cash = null;
let bank = null;
let bankTimer = null;
const changeTimers = {};

function flashChange(id, diff) {
    const el = $(id);
    el.textContent = (diff > 0 ? "+$" : "-$") + fmt(diff);
    el.classList.remove("plus", "minus");
    el.classList.add("show", diff > 0 ? "plus" : "minus");
    clearTimeout(changeTimers[id]);
    changeTimers[id] = setTimeout(() => el.classList.remove("show"), 4000);
}

function showBank() {
    $("bankLine").classList.add("show");
    clearTimeout(bankTimer);
    bankTimer = setTimeout(() => $("bankLine").classList.remove("show"), 5000);
}

function setMoney(newCash, newBank) {
    const first = cash === null;
    if (!first && newCash !== cash) flashChange("cashChange", newCash - cash);
    if (!first && newBank !== bank) {
        flashChange("bankChange", newBank - bank);
        showBank();
    }
    cash = newCash;
    bank = newBank;
    $("cash").textContent = fmt(cash);
    $("bank").textContent = fmt(bank);
    document.querySelector(".money").classList.add("ready");
    if (first) showBank();
}

if (typeof Events !== "undefined") {
    Events.Subscribe("money", (c, b) => setMoney(Number(c) || 0, Number(b) || 0));
} else {
    setMoney(500, 5000);
}
