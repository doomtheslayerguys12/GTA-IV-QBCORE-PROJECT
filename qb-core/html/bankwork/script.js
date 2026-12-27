// Bank work screens: staff terminal, customer counter, safe deposit keypad.
// The server decides everything; this page shows and asks.

const inGame = typeof Events !== "undefined";
const $ = (id) => document.getElementById(id);
const arr = (v) => (Array.isArray(v) ? v : Object.values(v || {}));
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const money = (n) => (n < 0 ? "-$" : "$") + Math.abs(Math.floor(n || 0)).toLocaleString("en-US");
const when = (ts) => { const d = new Date(ts * 1000); return `${d.getMonth() + 1}/${d.getDate()} ${d.toTimeString().slice(0, 5)}`; };

let mode = "";
let sizes = [];
let rentDays = 30;
let chosenSize = null;
let counterState = null;
let counterKind = null;

function send(name, args) {
    if (inGame) Events.Call(name, args || []);
    else console.log(name, args);
}

function status(id, text, ok) {
    const el = $(id);
    el.textContent = text || "";
    el.className = "status" + (text ? (ok === false ? " err" : ok ? " ok" : "") : "");
}

function setMode(m) {
    mode = m;
    ["terminal", "counter", "keypad"].forEach((s) => $(s).classList.toggle("hidden", s !== m));
    if (m === "keypad") { status("kStatus", ""); $("kPass").value = ""; $("kNumber").focus(); }
    if (m === "counter") { status("cStatus", "Loading..."); }
}

function historyHtml(list) {
    const rows = arr(list);
    if (!rows.length) return "<i>No transactions</i>";
    return rows.map((h) => `<div>${when(h.created_at)} &middot; <span class="${h.amount < 0 ? "minus" : "plus"}">${money(h.amount)}</span> &middot; ${esc(h.description)}</div>`).join("");
}

function chatHtml(messages, me) {
    return arr(messages).map((m) => `<div class="msg ${m.from === me ? "me" : "them"}">${esc(m.text)}</div>`).join("");
}

// ======================================================== Terminal
const KIND_LABEL = {
    deposit: "Deposit", withdraw: "Withdraw", transfer: "Transfer", help: "Help ticket",
    account: "Open a bank account", loan: "Loan", repay: "Loan repayment",
    invest: "Invest", cashout: "Cash out investment", card: "Debit card (customer chose a PIN)",
};
const MODE_LABEL = { installments: "daily installments", duedate: "pay all by the due date" };
let limits = {};
let loanKey = "";

function assetsHtml(a) {
    if (!a) return "";
    let html = "<br><b>Assets</b><br>";
    const pockets = arr(a.pockets);
    html += pockets.length ? pockets.map((p) => `<div class="asset">Pockets: ${esc(p.label)} x${p.amount}</div>`).join("") : "<div class='asset'>Pockets: nothing valuable</div>";
    arr(a.boxes).forEach((b) => {
        const items = arr(b.items).map((i) => `${esc(i.label)} x${i.amount}`).join(", ") || "empty";
        html += `<div class="asset">Box #${b.id} (${esc(b.size)}): ${items}${b.lockedBy ? ` <span class="locked">[collateral for loan #${b.lockedBy}]</span>` : ""}</div>`;
    });
    if (!arr(a.boxes).length) html += "<div class='asset'>No safe deposit box</div>";
    const loans = arr(a.loans);
    if (loans.length) {
        html += "<br><b>Loans</b><br>" + loans.map((l) => `<div class="asset">#${l.id}: ${money(l.paid)} / ${money(l.total)} &middot; ${esc(l.status)}</div>`).join("");
    }
    return html;
}

function fillLoanForm(r) {
    const key = `${r.customer && r.customer.citizenid}-${r.amount}-${r.mode}`;
    if (key === loanKey) return; // don't overwrite while the accountant is typing
    loanKey = key;
    $("loAmount").value = Math.min(r.amount || 0, limits.MaxAmount || 100000);
    $("loInterest").value = limits.MinInterest || 10;
    $("loDays").value = Math.min(Math.max(7, limits.MinDays || 3), limits.MaxDays || 30);
    const box = $("loBox");
    box.innerHTML = '<option value="0">No collateral</option>' + arr(r.assets && r.assets.boxes)
        .filter((b) => !b.lockedBy).map((b) => `<option value="${b.id}">Box #${b.id} (${esc(b.size)})</option>`).join("");
    $("loHint").textContent = `Limits: up to ${money(limits.MaxAmount)}, ${limits.MinInterest}-${limits.MaxInterest}% interest, ${limits.MinDays}-${limits.MaxDays} days. Customer wants: ${MODE_LABEL[r.mode] || r.mode}.`;
}

function renderTerminal(t) {
    $("tWho").textContent = t.logged ? `${t.name} - ${t.roleLabel}` : "";
    $("tLogout").classList.toggle("hidden", !t.logged);
    $("tLogin").classList.toggle("hidden", t.logged);
    const office = t.kind === "office";
    $("tCounter").classList.toggle("hidden", !t.logged || office);
    $("tOffice").classList.toggle("hidden", !t.logged || !office);
    if (t.message) status("tStatus", t.message, !/fail|no |left/i.test(t.message));

    if (t.limits) limits = t.limits;
    const r = t.request;
    $("tDecide").classList.add("hidden");
    $("tChat").classList.add("hidden");
    $("tLoan").classList.add("hidden");
    if (!r) {
        $("tReq").innerHTML = "No customer yet. Wait for someone at your window.";
        $("tAcc").innerHTML = "-";
        loanKey = "";
        return;
    }
    const c = r.customer || {};
    let html = `<b>${esc(c.name)}</b> (${esc(c.citizenid)})<br>Wants: <b>${KIND_LABEL[r.kind] || r.kind}</b>`;
    if (r.amount) html += ` <b>${money(r.amount)}</b>`;
    if (r.to) html += `<br>To citizen ID: <b>${esc(r.to)}</b>`;
    if (r.note) html += `<br>Note: ${esc(r.note)}`;
    if (r.mode) html += `<br>Repayment wish: ${MODE_LABEL[r.mode] || esc(r.mode)}`;
    if (r.purpose) html += `<br>Purpose: ${esc(r.purpose)}`;
    if (r.product) html += `<br>Product: <b>${esc(PRODUCT_LABEL[r.product] || r.product)}</b>${r.product === "term" ? " (" + r.days + " days)" : ""}`;
    if (r.investment) html += `<br>Investment: <b>#${r.investment}</b>`;
    if (r.offer) html += `<br><br><b>Offer sent:</b> ${money(r.offer.amount)} at ${r.offer.interest}% for ${r.offer.days} days = ${money(r.offer.total)}${r.offer.box ? `, box #${r.offer.box} as collateral` : ""}. Waiting for the customer...`;
    $("tReq").innerHTML = html;
    $("tAcc").innerHTML = `Bank: <b>${money(c.bank)}</b> &middot; Cash: <b>${money(c.cash)}</b>${assetsHtml(r.assets)}<br><br>${historyHtml(c.history)}`;
    if (r.kind === "loan") {
        if (!r.offer) { fillLoanForm(r); $("tLoan").classList.remove("hidden"); }
        return;
    }
    if (r.kind === "help") {
        $("tChat").classList.remove("hidden");
        $("tChatLog").innerHTML = chatHtml(r.messages, "staff");
        $("tChatLog").scrollTop = 1e9;
    } else {
        $("tDecide").classList.remove("hidden");
    }
}

function term(action, data) { send("qb-core:bw:term", [action, JSON.stringify(data || {})]); }

$("tLoginBtn").onclick = () => send("qb-core:bw:login");
$("tLogout").onclick = () => send("qb-core:bw:logout");
$("tStand").onclick = () => send("qb-core:bw:stand");
$("tHide").onclick = () => send("qb-core:bw:close");
$("tApprove").onclick = () => term("decide", { approve: true });
$("tDecline").onclick = () => term("decide", { approve: false });
$("tSend").onclick = () => { const v = $("tReply").value.trim(); if (v) { term("reply", { text: v }); $("tReply").value = ""; } };
$("tClose").onclick = () => term("close");
$("loOffer").onclick = () => term("offer", {
    amount: Number($("loAmount").value), interest: Number($("loInterest").value),
    days: Number($("loDays").value), box: Number($("loBox").value),
});
$("loDecline").onclick = () => term("decide", { approve: false });
$("loRefresh").onclick = () => term("loans");

document.querySelectorAll("#tOffice .tabs button").forEach((b) => {
    b.onclick = () => {
        document.querySelectorAll("#tOffice .tabs button").forEach((x) => x.classList.toggle("active", x === b));
        document.querySelectorAll("#tOffice .tab").forEach((x) => x.classList.toggle("hidden", x.id !== "tab-" + b.dataset.tab));
        if (b.dataset.tab === "boxes") term("boxes");
        if (b.dataset.tab === "loans") term("loans");
        if (b.dataset.tab === "investments") term("investments");
        if (b.dataset.tab === "transactions") term("transactions", { query: $("txQuery").value, min: $("txMin").value });
    };
});
$("txSearch").onclick = () => term("transactions", { query: $("txQuery").value, min: $("txMin").value });
$("cuSearch").onclick = () => term("customers", { query: $("cuQuery").value });
$("bxRefresh").onclick = () => term("boxes");

function renderOffice(action, rows) {
    if (action === "investments") return renderInvestOffice(rows || {});
    rows = arr(rows);
    if (action === "transactions") {
        let html = `<div class="tr th"><span>Time</span><span>Customer</span><span>Type</span><span>Amount</span><span>Balance</span><span>Description</span></div>`;
        html += rows.map((t) => `<div class="tr ${Math.abs(t.amount) >= 10000 ? "big-amount" : ""}">
            <span>${when(t.created_at)}</span><span>${esc((t.firstname || "?") + " " + (t.lastname || ""))}<br><small>${esc(t.citizenid)}</small></span>
            <span>${esc(t.kind)}</span><span class="${t.amount < 0 ? "minus" : "plus"}">${money(t.amount)}</span>
            <span>${money(t.balance)}</span><span>${esc(t.description)}</span></div>`).join("");
        $("txList").innerHTML = rows.length ? html : "<div class='card'>No transactions found</div>";
    } else if (action === "customers") {
        $("cuList").innerHTML = rows.length ? rows.map((c) => `<div class="card">
            <b>${esc(c.firstname)} ${esc(c.lastname)}</b> (${esc(c.citizenid)}) &middot; ${esc(c.nationality || "")}<br>
            Bank: <b>${money(c.bank ?? 0)}</b> &middot; Job: ${esc(c.job ? c.job + " / " + c.role : "none")} &middot; Boxes: ${esc(c.boxes || "none")}<br><br>
            ${historyHtml(c.history)}</div>`).join("") : "<div class='card'>No customer found</div>";
    } else if (action === "loans") {
        let html = `<div class="tr th"><span>#</span><span>Customer</span><span>Borrowed</span><span>Repaid</span><span>Type</span><span>Status</span><span>Details</span></div>`;
        html += rows.map((l) => {
            const next = l.status === "active" ? (l.mode === "installments" ? `next ${when(l.next_due)}, missed ${l.missed}` : `due ${when(l.due_at)}`) : "";
            const extra = [next, l.box_id ? `box #${l.box_id}` : "", l.employer ? `salary: ${l.employer}` : "", l.seized ? `seized: ${l.seized}` : "", `by ${l.accountant}`].filter(Boolean).join(" &middot; ");
            return `<div class="tr"><span>${l.id}</span><span>${esc((l.firstname || "?") + " " + (l.lastname || ""))}<br><small>${esc(l.citizenid)}</small></span>
                <span>${money(l.principal)} +${l.interest}%</span><span>${money(l.paid)} / ${money(l.total)}</span>
                <span>${esc(MODE_LABEL[l.mode] || l.mode)}</span><span class="${l.status === "defaulted" ? "minus" : l.status === "repaid" ? "plus" : ""}">${esc(l.status)}</span>
                <span>${extra}</span></div>`;
        }).join("");
        $("loList").innerHTML = rows.length ? html : "<div class='card'>No loans yet</div>";
    } else if (action === "boxes") {
        const now = Date.now() / 1000;
        let html = `<div class="tr th"><span>Box</span><span>Owner</span><span>Size</span><span>Rent</span><span>Paid until</span></div>`;
        html += rows.map((b) => `<div class="tr"><span>#${b.id}</span>
            <span>${esc((b.firstname || "?") + " " + (b.lastname || ""))} (${esc(b.owner)})</span><span>${esc(b.size)}</span>
            <span class="${b.paid_until > now ? "plus" : "minus"}">${b.paid_until > now ? "Paid" : "OVERDUE"}</span><span>${when(b.paid_until)}</span></div>`).join("");
        $("bxList").innerHTML = rows.length ? html : "<div class='card'>No boxes rented yet</div>";
        $("bxList").classList.add("boxes");
    }
}

// ======================================================== Counter
const SERVICE_LABEL = {
    deposit: "Deposit cash", withdraw: "Withdraw cash", transfer: "Transfer", help: "I have a problem",
    account: "Open an account", loan: "Request a loan", repay: "Repay my loan",
    invest: "Invest money", cashout: "Cash out investment", card: "Get a debit card",
};

function pickService(kind) {
    counterKind = kind;
    document.querySelectorAll("#cTabs button").forEach((b) => b.classList.toggle("active", b.dataset.kind === kind));
    const isMoney = ["deposit", "withdraw", "transfer", "repay"].includes(kind);
    $("cMoney").classList.toggle("hidden", !isMoney);
    $("cHelp").classList.toggle("hidden", kind !== "help");
    $("cAccount").classList.toggle("hidden", kind !== "account");
    $("cLoan").classList.toggle("hidden", kind !== "loan");
    $("cInvest").classList.toggle("hidden", kind !== "invest");
    $("cCard").classList.toggle("hidden", kind !== "card");
    $("cCashout").classList.toggle("hidden", kind !== "cashout");
    $("cTo").classList.toggle("hidden", kind !== "transfer");
    $("cNote").classList.toggle("hidden", kind !== "transfer");
}

function renderCounter(c) {
    counterState = c;
    $("cBank").textContent = c.account === false ? "no account" : money(c.bank);
    $("cCash").textContent = money(c.cash);
    $("cStaff").innerHTML = c.staff ? `Served by <b>${esc(c.staff)}</b> &middot; ${esc(c.role)}` : "Nobody is serving at this window.";
    status("cStatus", c.message || "", c.message ? c.ok : undefined);

    const r = c.request;
    $("cWait").classList.toggle("hidden", !r);
    $("cForm").classList.toggle("hidden", !!r || !c.staff || c.busy);
    if (c.busy && !r) status("cStatus", "The employee is busy with another customer - please wait", false);

    $("cOffer").classList.add("hidden");
    if (r) {
        const isHelp = r.kind === "help";
        if (r.kind === "loan" && r.offer) {
            const o = r.offer;
            const daily = Math.ceil(o.total / o.days);
            $("cWaitText").innerHTML = `<b>Loan offer</b><br>You get: <b>${money(o.amount)}</b><br>Interest: ${o.interest}%<br>
                You repay: <b>${money(o.total)}</b> within ${o.days} days<br>
                ${r.mode === "installments" ? `Daily installment: <b>${money(daily)}</b> (taken from your bank account)` : "Pay everything back before the due date (/repayloan)"}<br>
                ${o.box ? `Collateral: safe deposit box <b>#${o.box}</b> is locked until repaid and seized if you don't pay` : "No collateral"}`;
            $("cOffer").classList.remove("hidden");
        } else if (r.kind === "loan") {
            $("cWaitText").innerHTML = `Loan request for <b>${money(r.amount)}</b> sent. The accountant is checking your account and assets...`;
        } else if (r.kind === "account") {
            $("cWaitText").innerHTML = "Waiting for the accountant to open your account...";
        } else {
            $("cWaitText").innerHTML = isHelp ? "Your ticket is open. Chat with the employee below."
                : `Waiting for the employee: <b>${SERVICE_LABEL[r.kind]}</b> ${r.amount ? money(r.amount) : ""}${r.to ? " to " + esc(r.to) : ""}`;
        }
        $("cChat").classList.toggle("hidden", !isHelp);
        if (isHelp) { $("cChatLog").innerHTML = chatHtml(r.messages, "customer"); $("cChatLog").scrollTop = 1e9; }
        return;
    }

    fillInvest(c);
    const services = arr(c.services);
    $("cTabs").innerHTML = services.map((k) => `<button data-kind="${k}">${SERVICE_LABEL[k] || k}</button>`).join("");
    document.querySelectorAll("#cTabs button").forEach((b) => (b.onclick = () => pickService(b.dataset.kind)));
    if (services.length) pickService(services.includes(counterKind) ? counterKind : services[0]);
}

$("cClose").onclick = () => send("qb-core:bw:close");
$("cSend").onclick = () => {
    send("qb-core:bw:request", [JSON.stringify({ kind: counterKind, amount: Number($("cAmount").value), to: $("cTo").value, note: $("cNote").value })]);
    $("cAmount").value = "";
};
$("cHelpSend").onclick = () => {
    const text = $("cText").value.trim();
    if (!text) return status("cStatus", "Describe your problem", false);
    send("qb-core:bw:request", [JSON.stringify({ kind: "help", text })]);
    $("cText").value = "";
};
$("cAccountSend").onclick = () => send("qb-core:bw:request", [JSON.stringify({ kind: "account" })]);
$("cLoanSend").onclick = () => {
    const amount = Number($("cLoanAmount").value);
    if (!amount || amount < 100) return status("cStatus", "Enter at least $100", false);
    send("qb-core:bw:request", [JSON.stringify({ kind: "loan", amount, mode: $("cLoanMode").value, purpose: $("cLoanPurpose").value })]);
};
$("cAccept").onclick = () => send("qb-core:bw:loanAnswer", [true]);
$("cReject").onclick = () => send("qb-core:bw:loanAnswer", [false]);
$("cMsgSend").onclick =() => { const v = $("cMsg").value.trim(); if (v) { send("qb-core:bw:message", [v]); $("cMsg").value = ""; } };

// ======================================================== Investments (counter + back office)
const PRODUCT_LABEL = { savings: "Savings", fund: "Market fund", term: "Term deposit" };

function keepValue(select, html) {
    const old = select.value;
    select.innerHTML = html;
    if ([...select.options].some((o) => o.value === old)) select.value = old;
}

function investNote(p) {
    const prod = $("cInvProduct").value;
    if (!p) return "";
    if (prod === "savings") return `Grows ${p.savings}% every day, never loses. ${p.earlyFee}% fee if you take it out within ${p.earlyHours}h.`;
    if (prod === "fund") return `${esc(p.fundName)}: price now $${Number(p.price).toFixed(2)}. Moves every hour - can go up or down. ${p.earlyFee}% fee within ${p.earlyHours}h.`;
    return `Locked until the end, then paid out automatically with interest. Ending early: money back minus ${p.termPenalty}%, no interest.`;
}

function fillInvest(c) {
    const p = c.products;
    if (p) {
        keepValue($("cInvProduct"), `<option value="savings">Savings (${p.savings}% a day)</option>
            <option value="fund">${esc(p.fundName)} (risky)</option><option value="term">Term deposit (fixed)</option>`);
        keepValue($("cInvTerm"), arr(p.terms).map((t) => `<option value="${t.days}">${t.days} days: +${t.percent}%</option>`).join(""));
        $("cInvTerm").classList.toggle("hidden", $("cInvProduct").value !== "term");
        $("cInvNote").innerHTML = investNote(p) + ` Min ${money(p.min)}, max ${money(p.max)} invested.`;
    }
    const list = arr(c.investments);
    keepValue($("cCashList"), list.map((i) => `<option value="${i.id}">#${i.id} ${esc(i.label)}: ${money(i.value)} (you get ${money(i.cashout)})</option>`).join(""));
    const sel = list.find((i) => String(i.id) === $("cCashList").value);
    $("cCashNote").textContent = sel ? `Put in ${money(sel.principal)}, worth ${money(sel.value)} now.${sel.fee ? " Cashing out now: " + sel.fee + "." : ""}` : "";
}

$("cInvProduct").onchange = () => { if (counterState) fillInvest(counterState); };
$("cCashList").onchange = () => { if (counterState) fillInvest(counterState); };
$("cInvSend").onclick = () => {
    const amount = Number($("cInvAmount").value);
    if (!amount) return status("cStatus", "Enter an amount", false);
    send("qb-core:bw:request", [JSON.stringify({ kind: "invest", product: $("cInvProduct").value, days: Number($("cInvTerm").value), amount })]);
    $("cInvAmount").value = "";
};
$("cCashSend").onclick = () => {
    const id = Number($("cCashList").value);
    if (!id) return status("cStatus", "Choose an investment", false);
    send("qb-core:bw:request", [JSON.stringify({ kind: "cashout", id })]);
};

function renderInvestOffice(d) {
    const list = arr(d.list);
    $("ivPrice").textContent = `Market fund price: $${Number(d.price || 0).toFixed(2)}`;
    let html = `<div class="tr th"><span>#</span><span>Customer</span><span>Product</span><span>Put in</span><span>Worth</span><span>Profit</span><span>Details</span></div>`;
    html += list.map((i) => `<div class="tr"><span>${i.id}</span><span>${esc(i.name)}<br><small>${esc(i.citizenid)}</small></span>
        <span>${esc(i.label)}</span><span>${money(i.principal)}</span><span>${money(i.value)}</span>
        <span class="${i.profit < 0 ? "minus" : "plus"}">${money(i.profit)}</span>
        <span>${i.matures_at ? "ends " + when(i.matures_at) : "since " + when(i.created_at)}</span></div>`).join("");
    $("ivList").innerHTML = list.length ? html : "<div class='card'>No open investments</div>";
}
$("ivRefresh").onclick = () => term("investments");

// ======================================================== Keypad
document.querySelectorAll("[data-ktab]").forEach((b) => {
    b.onclick = () => {
        document.querySelectorAll("[data-ktab]").forEach((x) => x.classList.toggle("active", x === b));
        $("kOpen").classList.toggle("hidden", b.dataset.ktab !== "open");
        $("kRent").classList.toggle("hidden", b.dataset.ktab !== "rent");
        status("kStatus", "");
    };
});

function renderSizes() {
    $("kSizes").innerHTML = sizes.map((s) => `<div class="size ${chosenSize === s.key ? "active" : ""}" data-size="${s.key}">
        <span><b>${esc(s.label)}</b> &middot; ${s.slots} slots &middot; ${s.kg} kg</span><span>${money(s.rent)} / ${rentDays} days</span></div>`).join("");
    document.querySelectorAll(".size").forEach((el) => (el.onclick = () => { chosenSize = el.dataset.size; renderSizes(); }));
    $("kRentNote").textContent = `The first ${rentDays} days are paid from your bank account now, then every ${rentDays} days automatically. Your box number is given to you.`;
}

$("kOpenBtn").onclick = () => {
    const n = Number($("kNumber").value);
    if (!n) return status("kStatus", "Enter your box number", false);
    send("qb-core:bw:open", [n, $("kPass").value]);
    status("kStatus", "Checking...");
};
$("kRentBtn").onclick = () => {
    if (!chosenSize) return status("kStatus", "Choose a size", false);
    const a = $("kNewPass").value, b = $("kNewPass2").value;
    if (a.length < 4) return status("kStatus", "Password must be at least 4 characters", false);
    if (a !== b) return status("kStatus", "The passwords don't match", false);
    send("qb-core:bw:rent", [chosenSize, a]);
    status("kStatus", "Renting...");
};
$("kClose").onclick = () => send("qb-core:bw:close");

// ======================================================== Keys + events
document.addEventListener("keydown", (e) => {
    if (!mode) return;
    if (e.key === "Escape") { send("qb-core:bw:close"); return; }
    if (e.key === "Enter") {
        const id = document.activeElement && document.activeElement.id;
        if (id === "tReply") $("tSend").click();
        else if (id === "cMsg") $("cMsgSend").click();
        else if (id === "kPass" || id === "kNumber") $("kOpenBtn").click();
    }
});

if (inGame) {
    Events.Subscribe("init", (json) => {
        try { const d = JSON.parse(json); sizes = arr(d.sizes); rentDays = d.rentDays || 30; renderSizes(); } catch (e) {}
    });
    Events.Subscribe("mode", (m) => setMode(m));
    Events.Subscribe("terminal", (json) => { try { renderTerminal(JSON.parse(json)); } catch (e) {} });
    Events.Subscribe("office", (action, json) => { try { renderOffice(action, JSON.parse(json)); } catch (e) {} });
    Events.Subscribe("counter", (json) => { try { renderCounter(JSON.parse(json)); } catch (e) {} });
    Events.Subscribe("rented", (id, label) => {
        status("kStatus", `Box #${id} (${label}) is yours. Remember the number and password!`, true);
        $("kNumber").value = id;
        $("kNewPass").value = ""; $("kNewPass2").value = "";
        document.querySelector('[data-ktab="open"]').click();
        status("kStatus", `Box #${id} (${label}) is yours - open it now with your password`, true);
    });
}

// The game browser draws dropdown lists white-on-white, so every <select> is shown as a list of
// buttons instead. The real <select> stays (hidden) and keeps its value, so the rest of the code is unchanged.
function enhanceSelect(sel) {
    if (sel._chips) return;
    const box = document.createElement("div");
    box.className = "chips";
    sel.after(box);
    sel.style.display = "none";
    sel._chips = box;
    const build = () => {
        box.innerHTML = "";
        box.classList.toggle("hidden", sel.classList.contains("hidden"));
        [...sel.options].forEach((o) => {
            const b = document.createElement("button");
            b.type = "button";
            b.className = "chip" + (o.value === sel.value ? " active" : "");
            b.textContent = o.textContent;
            b.onclick = () => { sel.value = o.value; sel.dispatchEvent(new Event("change")); build(); };
            box.appendChild(b);
        });
    };
    build();
    // rebuild when the options are replaced or the select is shown / hidden
    new MutationObserver(build).observe(sel, { childList: true, attributes: true, attributeFilter: ["class"] });
}
document.querySelectorAll("select").forEach(enhanceSelect);

// Push-to-talk (N) while this screen has the keyboard; not while typing in a text box
const isTyping = () => { const t = document.activeElement && document.activeElement.tagName; return t === "INPUT" || t === "TEXTAREA"; };
let pttDown = false;
document.addEventListener("keydown", (e) => {
    if (mode && !pttDown && (e.key === "n" || e.key === "N") && !isTyping()) { pttDown = true; send("qb-core:bw:ptt", [true]); }
});
document.addEventListener("keyup", (e) => {
    if (pttDown && (e.key === "n" || e.key === "N")) { pttDown = false; send("qb-core:bw:ptt", [false]); }
});
window.addEventListener("blur", () => { if (pttDown) { pttDown = false; send("qb-core:bw:ptt", [false]); } });

// Debit card request: the PIN goes to the server only
$("cCardSend").onclick = () => {
    const a = $("cPin").value, b = $("cPin2").value;
    if (!/^\d{4}$/.test(a)) return status("cStatus", "The PIN must be 4 digits", false);
    if (a !== b) return status("cStatus", "The PINs don't match", false);
    send("qb-core:bw:request", [JSON.stringify({ kind: "card", pin: a })]);
    $("cPin").value = ""; $("cPin2").value = "";
};
