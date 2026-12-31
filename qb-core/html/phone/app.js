// QBCore IV smartphone. Talks to client/phone.lua, which relays to server/phone.lua.

const inGame = typeof Events !== "undefined";
const $ = (id) => document.getElementById(id);
const arr = (v) => (Array.isArray(v) ? v : Object.values(v || {}));
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) =>
    ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const nextFrame = () => new Promise((r) => requestAnimationFrame(() => r()));

const S = {
    me: { number: "", email: "", name: "" },
    contacts: [],
    view: "home",
    params: {},
    stack: [],
    unreadMsgs: 0,
    unreadMail: 0,
    unreadWork: 0,       // Work app: unread work mails + new applications (manager)
    workDraft: { to: "", subject: "", body: "" },
    call: null,          // { state: "calling"|"ringing"|"active", number, startedAt }
    dial: "",
    photoCache: new Map(),
    attachCache: new Map(),
    attach: null,        // { photoId, target: "thread"|"mail" } picture waiting to be sent
    msgDraft: "",
    mailDraft: { to: "", subject: "", body: "" },
    capture: null,       // screen capture stream (camera)
    shooting: false,
    isOpen: false,
};

// ---------------------------------------------------------------------------
// Server requests (promise based)
// ---------------------------------------------------------------------------

let reqSeq = 0;
const pending = new Map();

function api(action, data) {
    if (!inGame) return Promise.resolve(mockApi(action, data || {}));
    return new Promise((resolve, reject) => {
        const id = ++reqSeq;
        pending.set(id, { resolve, reject });
        Events.Call("qb-core:phone:request", [id, action, JSON.stringify(data || {})]);
        setTimeout(() => {
            if (pending.has(id)) {
                pending.delete(id);
                reject(new Error("No response from server"));
            }
        }, 20000);
    });
}

function onReply(id, ok, json) {
    const p = pending.get(id);
    if (!p) return;
    pending.delete(id);
    let data = {};
    try { data = JSON.parse(json); } catch (e) {}
    if (ok) p.resolve(data);
    else p.reject(new Error((data && data.error) || "Failed"));
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

function fmtTime(ts) {
    const d = new Date(ts * 1000);
    const now = new Date();
    const hm = d.toTimeString().slice(0, 5);
    if (d.toDateString() === now.toDateString()) return hm;
    return `${d.getMonth() + 1}/${d.getDate()} ${hm}`;
}

function contactName(number) {
    const c = S.contacts.find((x) => x.number === number);
    return c ? c.name : number;
}

function initials(name) {
    const parts = String(name).split(/\s+/).filter(Boolean);
    if (!parts.length || /^\d/.test(name)) return "#";
    return (parts[0][0] + (parts[1] ? parts[1][0] : "")).toUpperCase();
}

function formatDial(digits) {
    return digits.length > 3 ? digits.slice(0, 3) + "-" + digits.slice(3) : digits;
}

let toastTimer = null;
function toast(text) {
    const t = $("toast");
    t.textContent = text;
    t.classList.add("show");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => t.classList.remove("show"), 2600);
}

// Banner while the phone is closed
let bannerTimer = null;
function showBanner(title, text, persistent) {
    if (S.isOpen) { toast(`${title}: ${text}`); return; }
    $("bannerTitle").textContent = title;
    $("bannerText").textContent = text;
    document.body.classList.add("peek");
    clearTimeout(bannerTimer);
    if (!persistent) bannerTimer = setTimeout(hideBanner, 4500);
}
function hideBanner() {
    clearTimeout(bannerTimer);
    if (!document.body.classList.contains("peek")) return;
    document.body.classList.remove("peek");
    if (inGame) Events.Call("qb-core:phone:peekDone", []);
}

async function loadContacts() {
    try { S.contacts = arr((await api("getContacts")).list); } catch (e) {}
}

async function refreshBadges() {
    try {
        const conv = arr((await api("getConversations")).list);
        S.unreadMsgs = conv.reduce((n, c) => n + (c.unread || 0), 0);
        const mails = arr((await api("getMails")).list);
        S.unreadMail = mails.filter((m) => !m.is_read).length;
        try {
            const w = await api("workInfo");
            S.unreadWork = w.hasJob ? (w.unread || 0) + (w.newApps || 0) : 0;
        } catch (e) {}
        if (S.view === "home") render();
    } catch (e) {}
}

// ---------------------------------------------------------------------------
// Navigation
// ---------------------------------------------------------------------------

let renderToken = 0;

function go(view, params) {
    if (S.view !== view || JSON.stringify(S.params) !== JSON.stringify(params || {})) {
        S.stack.push({ view: S.view, params: S.params });
    }
    S.view = view;
    S.params = params || {};
    render();
}

function back() {
    const prev = S.stack.pop();
    S.view = prev ? prev.view : "home";
    S.params = prev ? prev.params : {};
    if (S.view === "call" && !S.call) { S.view = "home"; S.params = {}; }
    render();
}

function home() {
    S.stack = [];
    S.view = "home";
    S.params = {};
    render();
}

async function render() {
    const token = ++renderToken;
    const view = VIEWS[S.view] || VIEWS.home;
    let html;
    try {
        html = await view(S.params);
    } catch (e) {
        html = header("Error") + `<div class="empty">${esc(e.message)}</div>`;
    }
    if (token !== renderToken) return; // a newer render started meanwhile
    $("app").innerHTML = html;
    $("app").querySelectorAll("select").forEach(enhanceSelect);
    if (AFTER[S.view]) AFTER[S.view](S.params);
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
    new MutationObserver(build).observe(sel, { childList: true, attributes: true, attributeFilter: ["class"] });
}

function header(title, right) {
    return `<div class="header">
        <button class="back" data-action="back">‹ Back</button>
        <h2>${esc(title)}</h2>${right || ""}</div>`;
}

// ---------------------------------------------------------------------------
// Views
// ---------------------------------------------------------------------------

const APPS = [
    { id: "phone", label: "Phone", glyph: "📞", color: "#27ae60" },
    { id: "messages", label: "Messages", glyph: "💬", color: "#2f80ed", badge: () => S.unreadMsgs },
    { id: "contacts", label: "Contacts", glyph: "👤", color: "#8e44ad" },
    { id: "mail", label: "Mail", glyph: "✉️", color: "#e67e22", badge: () => S.unreadMail },
    { id: "browser", label: "Internet", glyph: "🌐", color: "#16a085" },
    { id: "camera", label: "Camera", glyph: "📷", color: "#34495e" },
    { id: "gallery", label: "Gallery", glyph: "🖼️", color: "#c0392b" },
    { id: "bank", label: "Bank", glyph: "🏦", color: "#198754" },
    { id: "work", label: "Work", glyph: "💼", color: "#2f5fb3", badge: () => S.unreadWork },
];

const money = (n) => (n < 0 ? "-$" : "$") + Math.abs(Math.floor(n || 0)).toLocaleString("en-US");

const VIEWS = {
    home() {
        const now = new Date();
        return `
            <div class="home-time">${now.toTimeString().slice(0, 5)}</div>
            <div class="home-date">${now.toDateString()}</div>
            <div class="grid">${APPS.map((a) => {
                const b = a.badge ? a.badge() : 0;
                return `<div class="icon" data-action="openApp" data-app="${a.id}">
                    <div class="glyph" style="background:${a.color}">${a.glyph}${b ? `<span class="badge">${b}</span>` : ""}</div>
                    <div class="label">${a.label}</div></div>`;
            }).join("")}</div>`;
    },

    // ----- Phone -----
    async phone(p) {
        const tab = p.tab || "keypad";
        const tabs = `<div class="tabs">
            <button class="tab ${tab === "keypad" ? "active" : ""}" data-action="phoneTab" data-tab="keypad">Keypad</button>
            <button class="tab ${tab === "recents" ? "active" : ""}" data-action="phoneTab" data-tab="recents">Recents</button></div>`;

        if (tab === "recents") {
            const res = await api("getCalls");
            const list = arr(res.list);
            return header("Phone") + tabs + (list.length ? list.map((c) => {
                const outgoing = c.caller === res.me;
                const other = outgoing ? c.callee : c.caller;
                const missed = !outgoing && c.status !== "answered";
                return `<div class="list-item" data-action="call" data-number="${esc(other)}">
                    <div class="avatar">${outgoing ? "↗" : "↙"}</div>
                    <div class="grow"><div class="title" style="${missed ? "color:#ff6b6b" : ""}">${esc(contactName(other))}</div>
                    <div class="sub">${esc(c.status)} · ${fmtTime(c.created_at)}</div></div></div>`;
            }).join("") : `<div class="empty">No calls yet</div>`);
        }

        const keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "", "0", ""];
        return header("Phone") + tabs + `
            <div class="dial-display">${esc(formatDial(S.dial)) || "&nbsp;"}</div>
            <div class="keypad">${keys.map((k) => k
                ? `<button class="key" data-action="dialKey" data-key="${k}">${k}</button>`
                : `<span></span>`).join("")}</div>
            <div class="dial-actions">
                <button class="round green" data-action="dialCall">📞</button>
                <button class="round gray" data-action="dialDelete">⌫</button>
            </div>`;
    },

    call() {
        const c = S.call;
        if (!c) return header("Phone") + `<div class="empty">No active call</div>`;
        // saved contact name first, otherwise the caller's own name (caller ID), otherwise the number
        const saved = contactName(c.number);
        const name = saved !== c.number ? saved : (c.name || c.number);
        let status = "Calling...";
        if (c.state === "ringing") status = "Incoming call";
        if (c.state === "active") {
            const s = Math.floor((Date.now() - c.startedAt) / 1000);
            status = `${String(Math.floor(s / 60)).padStart(2, "0")}:${String(s % 60).padStart(2, "0")}`;
        }
        return `<div class="callscreen">
            <div class="call-avatar">${esc(initials(name))}</div>
            <div class="call-name">${esc(name)}</div>
            ${name !== c.number ? `<div class="call-status">${esc(c.number)}</div>` : ""}
            <div class="call-status" id="callStatus">${status}</div>
            <div class="call-actions">
                ${c.state === "ringing" ? `<button class="round green" data-action="answerCall">📞</button>` : ""}
                <button class="round red" data-action="endCall">✖</button>
            </div></div>`;
    },

    // ----- Messages -----
    async messages() {
        await loadContacts();
        const list = arr((await api("getConversations")).list);
        S.unreadMsgs = list.reduce((n, c) => n + (c.unread || 0), 0);
        return header("Messages", `<button class="hbtn" data-action="newMessage">New</button>`) +
            (list.length ? list.map((c) => `
                <div class="list-item ${c.unread ? "unread" : ""}" data-action="openThread" data-number="${esc(c.number)}">
                    <div class="avatar">${esc(initials(contactName(c.number)))}</div>
                    <div class="grow"><div class="title">${esc(contactName(c.number))}</div>
                    <div class="sub">${esc(c.last)}</div></div>
                    <div class="sub">${fmtTime(c.time)}</div>${c.unread ? `<span class="dot"></span>` : ""}
                </div>`).join("") : `<div class="empty">No messages yet</div>`);
    },

    newMessage() {
        return header("New message") + `<div class="section">
            <input id="newNumber" placeholder="Number (555-1234)" maxlength="8">
            <button class="btn full" data-action="startThread">Open chat</button>
            <p class="muted" style="margin-top:12px">Or pick someone from your contacts.</p></div>
            ${S.contacts.map((c) => `<div class="list-item" data-action="openThread" data-number="${esc(c.number)}">
                <div class="avatar">${esc(initials(c.name))}</div>
                <div class="grow"><div class="title">${esc(c.name)}</div><div class="sub">${esc(c.number)}</div></div></div>`).join("")}`;
    },

    async thread(p) {
        const list = arr((await api("getMessages", { number: p.number })).list);
        return header(contactName(p.number), `<button class="hbtn" data-action="call" data-number="${esc(p.number)}">📞</button>`) +
            `<div class="thread" id="thread">${list.map((m) => `
                <div class="bubble ${m.sender === S.me.number ? "me" : "them"}">${attachmentHtml(m.attachment_id)}${esc(m.body)}<span class="time">${fmtTime(m.created_at)}</span></div>`).join("")
            || `<div class="empty">Say hi 👋</div>`}</div>
            ${attachPreview("thread")}
            <div class="composer">
            <button class="small-btn" data-action="pickPhoto" data-target="thread" title="Attach photo">📎</button>
            <input id="msgInput" placeholder="Message" maxlength="500" value="${esc(S.msgDraft)}">
            <button class="btn" data-action="sendMessage" data-number="${esc(p.number)}">Send</button></div>`;
    },

    // Choose a gallery photo to attach
    async pickPhoto(p) {
        const list = arr((await api("getPhotos")).list);
        return header("Choose a photo") +
            (list.length ? `<div class="gallery">${list.map((ph) =>
                `<div class="thumb" data-action="choosePhoto" data-id="${ph.id}" data-target="${esc(p.target)}" data-thumb="${ph.id}"></div>`).join("")}</div>`
                : `<div class="empty">No photos yet - take one with the Camera app</div>`);
    },

    // A picture received in a message / mail
    async attachment(p) {
        const data = await getAttachmentData(p.id);
        return header("Picture") + `<img class="photo-full" src="${data}" data-action="viewPhoto" title="Tap for full screen">
            <p class="tap-hint">Tap the photo for full screen</p>
            <div class="section"><button class="btn full" data-action="saveAttachment" data-id="${p.id}">Save to Gallery</button></div>`;
    },

    // ----- Contacts -----
    async contacts() {
        await loadContacts();
        return header("Contacts", `<button class="hbtn" data-action="addContact">＋</button>`) +
            `<div class="section"><div class="card" style="background:rgba(255,255,255,0.05);border-radius:10px;padding:10px 12px">
                <div class="title">${esc(S.me.name)}</div>
                <div class="sub">📞 ${esc(S.me.number)}</div>
                <div class="sub">✉️ ${esc(S.me.email)}</div></div></div>` +
            (S.contacts.length ? S.contacts.map((c) => `
                <div class="list-item">
                    <div class="avatar">${esc(initials(c.name))}</div>
                    <div class="grow"><div class="title">${esc(c.name)}</div><div class="sub">${esc(c.number)}</div></div>
                    <button class="small-btn" data-action="call" data-number="${esc(c.number)}">📞</button>
                    <button class="small-btn" data-action="openThread" data-number="${esc(c.number)}">💬</button>
                    <button class="small-btn" data-action="deleteContact" data-id="${c.id}">🗑</button>
                </div>`).join("") : `<div class="empty">No contacts yet</div>`);
    },

    addContact(p) {
        return header("New contact") + `<div class="section">
            <input id="contactName" placeholder="Name" maxlength="24">
            <input id="contactNumber" placeholder="Number (555-1234)" maxlength="8" value="${esc(p.number || "")}">
            <button class="btn full" data-action="saveContact">Save</button></div>`;
    },

    // ----- Mail -----
    async mail() {
        const list = arr((await api("getMails")).list);
        S.unreadMail = list.filter((m) => !m.is_read).length;
        return header("Mail", `<button class="hbtn" data-action="composeMail">✏️</button>`) +
            `<div class="section muted">Your address: ${esc(S.me.email)}</div>` +
            (list.length ? list.map((m) => `
                <div class="list-item ${m.is_read ? "" : "unread"}" data-action="readMail" data-id="${m.id}">
                    <div class="grow"><div class="title">${m.attachment_id ? "📎 " : ""}${esc(m.subject)}</div><div class="sub">${esc(m.sender)}</div></div>
                    <div class="sub">${fmtTime(m.created_at)}</div>${m.is_read ? "" : `<span class="dot"></span>`}
                </div>`).join("") : `<div class="empty">Inbox is empty</div>`);
    },

    async readMail(p) {
        const m = await api("readMail", { id: p.id });
        return header("Mail") + `<div class="section">
            <div class="title" style="font-size:16px;white-space:normal">${esc(m.subject)}</div>
            <div class="sub">From: ${esc(m.sender)}</div>
            <div class="sub">${fmtTime(m.created_at)}</div></div>
            ${m.attachment_id ? `<div class="section">${attachmentHtml(m.attachment_id)}</div>` : ""}
            <div class="mail-body">${esc(m.body)}</div>
            <div class="section" style="display:flex;gap:8px">
                <button class="btn" data-action="replyMail" data-to="${esc(m.sender)}" data-subject="${esc(m.subject)}">Reply</button>
                <button class="btn red" data-action="deleteMail" data-id="${m.id}">Delete</button></div>`;
    },

    composeMail() {
        const d = S.mailDraft;
        return header("New mail") + `<div class="section">
            <input id="mailTo" placeholder="To (name@lcmail.net)" maxlength="80" value="${esc(d.to)}">
            <input id="mailSubject" placeholder="Subject" maxlength="80" value="${esc(d.subject)}">
            <textarea id="mailBody" placeholder="Write your mail..." maxlength="2000">${esc(d.body)}</textarea>
            ${attachPreview("mail")}
            <div style="display:flex;gap:8px">
                <button class="btn gray" data-action="pickPhoto" data-target="mail">📎 Photo</button>
                <button class="btn" style="flex:1" data-action="sendMail">Send</button>
            </div></div>`;
    },

    // ----- Work app (employee portal) -----
    async work() {
        const w = await api("workInfo");
        if (!w.hasJob) {
            return header("Work") + `<div class="empty">You don't work anywhere yet.<br><br>
                Find jobs on <a data-go="jobline.lc">JobLine</a> (Internet app).</div>`;
        }
        S.unreadWork = (w.unread || 0) + (w.newApps || 0);
        const since = w.dutySince ? Math.max(0, Math.floor((w.now - w.dutySince) / 60)) : 0;
        const tile = (action, glyph, label, badge) => `
            <div class="list-item" data-action="${action}">
                <span class="work-glyph">${glyph}</span><div class="grow"><div class="title">${label}</div></div>
                ${badge ? `<span class="work-badge">${badge}</span>` : ""}<span class="sub">›</span>
            </div>`;
        return header("Work") + `
            <div class="section work-card">
                <div class="work-company">${esc(w.company)}</div>
                <div class="title" style="font-size:18px">${esc(w.role)}</div>
                <div class="sub">${esc(w.branch)}</div>
                <div class="work-mail">✉️ ${esc(w.email)}</div>
            </div>
            <div class="section work-shift">
                <div><span class="sub">Status</span><b class="${w.onDuty ? "on" : "off"}">${w.onDuty ? "ON DUTY" : "Off duty"}</b></div>
                <div><span class="sub">Pay</span><b>${money(w.pay)} / ${w.payMinutes} min</b></div>
                <div><span class="sub">This shift</span><b>${w.onDuty ? `${since} min (${w.shiftMinutes} at work)` : "-"}</b></div>
            </div>
            ${tile("workInbox", "📥", "Work inbox", w.unread)}
            ${tile("workStaff", "👥", "Staff")}
            ${w.isBoss ? tile("workApps", "📄", "Applications", w.newApps) : ""}
            <p class="muted" style="padding:10px 16px">/duty at work goes on / off duty. You are paid only on duty, inside your branch.</p>`;
    },

    async workInbox() {
        const res = await api("workMails");
        const list = arr(res.list);
        return header("Work inbox", `<button class="hbtn" data-action="workCompose">✏️</button>`) +
            `<div class="section muted">${esc(res.email)}</div>` +
            (list.length ? list.map((m) => `
                <div class="list-item ${m.is_read ? "" : "unread"}" data-action="workRead" data-id="${m.id}">
                    <div class="grow"><div class="title">${esc(m.subject)}</div><div class="sub">${esc(m.sender)}</div></div>
                    <div class="sub">${fmtTime(m.created_at)}</div>${m.is_read ? "" : `<span class="dot"></span>`}
                </div>`).join("") : `<div class="empty">No work mail yet</div>`);
    },

    async workMail(p) {
        const m = await api("workRead", { id: p.id });
        return header("Work mail") + `<div class="section">
            <div class="title" style="font-size:16px;white-space:normal">${esc(m.subject)}</div>
            <div class="sub">From: ${esc(m.sender)}</div>
            <div class="sub">${fmtTime(m.created_at)}</div></div>
            <div class="mail-body">${esc(m.body)}</div>
            <div class="section" style="display:flex;gap:8px">
                <button class="btn" data-action="workReply" data-to="${esc(m.sender)}" data-subject="${esc(m.subject)}">Reply</button>
                <button class="btn red" data-action="workDeleteMail" data-id="${m.id}">Delete</button></div>`;
    },

    workCompose() {
        const d = S.workDraft;
        return header("New work mail") + `<div class="section">
            <input id="workTo" placeholder="To (name@...)" maxlength="80" value="${esc(d.to)}">
            <input id="workSubject" placeholder="Subject" maxlength="80" value="${esc(d.subject)}">
            <textarea id="workBody" placeholder="Write your mail..." maxlength="2000">${esc(d.body)}</textarea>
            <button class="btn full" data-action="workSendMail">Send from work address</button></div>`;
    },

    async workStaff() {
        const res = await api("workStaff");
        const list = arr(res.list);
        return header("Staff") + `<div class="section muted">${esc(res.branch)}</div>` +
            (list.length ? list.map((s) => `
                <div class="list-item" ${s.email ? `data-action="workReply" data-to="${esc(s.email)}" data-subject=""` : ""}>
                    <span class="status-dot ${s.onDuty ? "duty" : s.online ? "online" : ""}"></span>
                    <div class="grow"><div class="title">${esc(s.name)}${s.isBoss ? " ⭐" : ""}</div>
                    <div class="sub">${esc(s.role)} · ${s.onDuty ? "on duty" : s.online ? "online" : "offline"}${s.id ? ` · id ${s.id}` : ""}</div>
                    <div class="sub">${esc(s.email || "")}</div></div>
                </div>`).join("") : `<div class="empty">Nobody works here yet</div>`) +
            `<p class="muted" style="padding:10px 16px">Tap someone to write them a work mail.</p>`;
    },

    async workApps() {
        const list = arr((await api("workApps")).list);
        const label = { new: "New", invited: "Interview", offered: "Offer sent", rejected: "Rejected" };
        return header("Applications") +
            (list.length ? list.map((a) => `
                <div class="list-item ${a.status === "new" ? "unread" : ""}" data-action="workOpenApp" data-id="${a.id}">
                    <div class="grow"><div class="title">${esc(a.name)}</div><div class="sub">${esc(a.roleLabel)} · ${fmtTime(a.created_at)}</div></div>
                    <span class="app-status ${esc(a.status)}">${label[a.status] || esc(a.status)}</span>
                </div>`).join("") : `<div class="empty">No applications yet</div>`);
    },

    async workApp(p) {
        const a = await api("workApp", { id: p.id });
        const done = a.status === "rejected" || a.status === "offered";
        return header("Application") + `<div class="section">
            <div class="title" style="font-size:17px">${esc(a.name)}</div>
            <div class="sub">${esc(a.roleLabel)} · ${fmtTime(a.created_at)} · ${a.online ? "🟢 online" : "offline"}</div>
            <div class="sub">✉️ ${esc(a.email)} &nbsp; 📞 ${esc(a.phone || "-")}</div></div>
            <div class="mail-body">${esc(a.reason)}</div>
            <div class="section">
                ${done ? `<p class="muted">This application is ${a.status === "offered" ? "done - the job offer was sent" : "rejected"}.</p>` : `
                <label class="field-label">Message to add to the mail (optional)</label>
                <textarea id="appNote" maxlength="500" style="height:80px" placeholder="e.g. Come tomorrow at 18:00"></textarea>
                <div style="display:flex;gap:8px;margin-top:8px">
                    <button class="btn" style="flex:1" data-action="workAppAction" data-id="${a.id}" data-act="invite">📅 Interview</button>
                    <button class="btn green" style="flex:1" data-action="workAppAction" data-id="${a.id}" data-act="hire">✅ Hire</button>
                    <button class="btn red" style="flex:1" data-action="workAppAction" data-id="${a.id}" data-act="reject">✖ Reject</button>
                </div>
                <p class="muted" style="margin-top:8px">Hire sends the job offer (they must be online and type /acceptjob).</p>`}
            </div>`;
    },

    // ----- Job application (from the JobLine website) -----
    async jobApply(p) {
        const info = await api("jobInfo", { job: p.job });
        const roles = arr(info.roles);
        let warn = "";
        if (info.myJob) warn = `<p class="message">You already have a job - quit it first (/quitjob) to apply.</p>`;
        const branches = arr(info.branches);
        if (!info.myJob && !branches.some((b) => b.hasManager)) warn = `<p class="message">No branch has a manager right now, so nobody can read applications. Try again later.</p>`;
        return header("Apply: " + info.label) + `<div class="section">
            ${warn}
            ${branches.length > 1 ? `<label class="field-label">Branch</label>
            <select id="jobBranch">${branches.map((b) =>
                `<option value="${b.id}">${esc(b.name.replace(/^.* - /, ""))}${b.hasManager ? "" : " (no manager)"}</option>`).join("")}</select>` : ""}
            <label class="field-label">Position</label>
            <select id="jobRole">${roles.map((r) =>
                `<option value="${esc(r.key)}">${esc(r.label)} - $${esc(r.pay)}</option>`).join("")}</select>
            <label class="field-label">Your e-mail (the manager answers here)</label>
            <input id="jobEmail" maxlength="80" value="${esc(info.email || "")}" placeholder="name@lcmail.net">
            <label class="field-label">Why do you want to join?</label>
            <textarea id="jobReason" maxlength="1000" placeholder="Tell the manager about yourself..."></textarea>
            <button class="btn full" data-action="sendJobApp" data-job="${esc(p.job)}">Send application</button>
        </div>`;
    },

    // ----- Internet -----
    browser(p) {
        const site = p.address && SITES[p.address];
        if (!site) {
            return header("Internet") + `<div class="urlbar">www.home.lc</div><div class="home-sites">` +
                Object.entries(SITES).map(([addr, s]) => `
                    <div class="site-link" data-go="${addr}"><span class="glyph">${s.icon}</span>
                    <div><div class="title">${esc(s.name)}</div><div class="sub">www.${addr}</div></div></div>`).join("") +
                `</div>`;
        }
        return header(site.name) + `<div class="urlbar">www.${esc(p.address)}</div>
            <div class="site"><div class="site-head" style="background:${site.color}">
                <h1>${site.icon} ${esc(site.name)}</h1><p>${esc(site.tagline)}</p></div>
            <div class="site-body">${site.render()}</div></div>`;
    },

    // ----- Camera / gallery -----
    camera() {
        return header("Camera") + `<div class="section">
            <p style="margin-bottom:12px">The phone and HUD will hide so you can aim with your normal game camera.</p>
            <p class="muted" style="margin-bottom:16px">ENTER takes a photo, BACKSPACE comes back to the phone.
            Needs "Allow Screen Sharing (Video)" in the HappinessMP launcher (Options &gt; WebUI).</p>
            <button class="btn full" data-action="openCamera">📷 Open camera</button></div>`;
    },

    async gallery() {
        const list = arr((await api("getPhotos")).list);
        return header("Gallery", `<button class="hbtn" data-action="openApp" data-app="camera">📷</button>`) +
            (list.length ? `<div class="gallery">${list.map((ph) =>
                `<div class="thumb" data-action="openPhoto" data-id="${ph.id}" data-thumb="${ph.id}">
                    <button class="thumb-del" data-action="deleteThumb" data-id="${ph.id}" title="Delete">🗑</button></div>`).join("")}</div>`
                : `<div class="empty">No photos yet</div>`);
    },

    // ----- Bank -----
    async bank() {
        const b = await api("bankInfo");
        const list = arr(b.history);
        return header("Bank", `<button class="hbtn" data-action="bankTransferView">💸</button>`) + `
            <div class="section bank-card">
                <div class="sub">${esc(b.name)}</div>
                <div class="bank-balance">${money(b.balance)}</div>
                <div class="sub">Account: <b>${esc(b.citizenid)}</b> · Cash on you: ${money(b.cash)}</div>
                <button class="btn full" style="margin-top:10px" data-action="bankTransferView">Send money</button>
                <button class="btn full" style="margin-top:8px" data-action="investView">📈 Investments</button>
            </div>
            <div class="section muted">Recent activity</div>` +
            (list.length ? list.map((h) => `
                <div class="list-item">
                    <div class="grow"><div class="title">${esc(h.description)}</div><div class="sub">${fmtTime(h.created_at)}</div></div>
                    <div class="bank-amt ${h.amount >= 0 ? "plus" : "minus"}">${h.amount >= 0 ? "+" : ""}${money(h.amount)}</div>
                </div>`).join("") : `<div class="empty">No transactions yet</div>`);
    },

    async invest() {
        const d = await api("investInfo");
        const p = d.products || {};
        const hist = arr(d.history).map((h) => Number(h.price));
        let chart = "";
        if (hist.length > 1) {
            const min = Math.min(...hist), max = Math.max(...hist), span = max - min || 1;
            const pts = hist.map((v, i) => `${(i / (hist.length - 1)) * 280},${60 - ((v - min) / span) * 56 - 2}`).join(" ");
            const up = hist[hist.length - 1] >= hist[0];
            chart = `<svg viewBox="0 0 280 60" class="invest-chart"><polyline points="${pts}" fill="none"
                stroke="${up ? "#2ecc71" : "#e74c3c"}" stroke-width="2"/></svg>`;
        }
        const list = arr(d.list);
        const terms = arr(p.terms).map((t) => `<option value="term:${t.days}">Term ${t.days} days: +${t.percent}% (locked)</option>`).join("");
        return header("Investments") + `
            <div class="section bank-card">
                <div class="sub">${esc(p.fundName || "Market fund")}</div>
                <div class="bank-balance">$${Number(p.price || 0).toFixed(2)}</div>
                ${chart}
                <div class="sub">Last 24 hours · Bank: ${money(d.balance)}</div>
            </div>
            <div class="section">
                <select id="invProduct">
                    <option value="savings">Savings: +${p.savings}% a day, never loses</option>
                    <option value="fund">Market fund: risky, can go up or down</option>
                    ${terms}
                </select>
                <input id="invAmount" type="number" min="${p.min || 100}" placeholder="Amount ($)">
                <button class="btn full" data-action="investBuy">Invest</button>
                <p class="muted" style="margin-top:6px">${p.earlyFee}% fee if you cash out savings/fund within ${p.earlyHours}h.
                    Ending a term early: ${p.termPenalty}% penalty, no interest.</p>
            </div>
            <div class="section muted">My investments</div>` +
            (list.length ? list.map((i) => `
                <div class="list-item">
                    <div class="grow"><div class="title">#${i.id} ${esc(i.label)}${i.product === "term" ? ` (${i.days}d)` : ""}</div>
                        <div class="sub">In ${money(i.principal)} · Now ${money(i.value)}${i.matures_at ? " · ends " + fmtTime(i.matures_at) : ""}</div></div>
                    <div class="grow" style="text-align:right">
                        <div class="bank-amt ${i.profit >= 0 ? "plus" : "minus"}">${i.profit >= 0 ? "+" : ""}${money(i.profit)}</div>
                        <button class="btn" data-action="investSell" data-id="${i.id}">Cash out ${money(i.cashout)}</button>
                    </div>
                </div>`).join("") : `<div class="empty">Nothing invested yet</div>`);
    },

    bankTransfer() {
        return header("Send money") + `<div class="section">
            <input id="bankTo" placeholder="Citizen ID (ABC12345)" maxlength="12">
            <input id="bankAmount" type="number" min="1" placeholder="Amount ($)">
            <input id="bankNote" placeholder="Note (optional)" maxlength="60">
            <button class="btn full" data-action="bankSend">Send</button>
            <p class="muted" style="margin-top:10px">The citizen ID is on their ID card.</p></div>`;
    },

    async photo(p) {
        const data = await getPhotoData(p.id);
        return header("Photo") + `<img class="photo-full" src="${data}" data-action="viewPhoto" title="Tap for full screen">
            <p class="tap-hint">Tap the photo for full screen</p>
            <div class="section"><button class="btn red full" data-action="deletePhoto" data-id="${p.id}">Delete photo</button></div>`;
    },
};

// Picture inside a message bubble / mail (loaded after the view is shown)
function attachmentHtml(id) {
    if (!id) return "";
    return `<img class="att" data-att="${Number(id)}" data-action="viewAttachment" data-id="${Number(id)}" alt="📷 loading...">`;
}

// "Photo attached" strip above the composer
function attachPreview(target) {
    if (!S.attach || S.attach.target !== target) return "";
    const cached = S.photoCache.get(S.attach.photoId);
    return `<div class="attach-preview">
        <div class="attach-thumb" style="${cached ? `background-image:url('${cached}')` : ""}"></div>
        <span class="grow">📷 Photo attached</span>
        <button class="small-btn" data-action="clearAttach">✕</button></div>`;
}

async function loadThumbs(view) {
    for (const el of document.querySelectorAll("[data-thumb]")) {
        if (S.view !== view) return;
        try {
            const data = await getPhotoData(Number(el.dataset.thumb));
            el.style.backgroundImage = `url("${data}")`;
        } catch (e) {}
    }
}

async function loadAttachments(view) {
    for (const el of document.querySelectorAll("[data-att]")) {
        if (S.view !== view) return;
        try { el.src = await getAttachmentData(Number(el.dataset.att)); }
        catch (e) { el.alt = "📷 picture unavailable"; }
    }
}

// Runs after a view is in the page
const AFTER = {
    async thread() {
        const t = $("app");
        t.scrollTop = t.scrollHeight;
        const input = $("msgInput");
        if (input) input.focus();
        await loadAttachments("thread");
        t.scrollTop = t.scrollHeight;
    },
    readMail() { loadAttachments("readMail"); },
    gallery() { loadThumbs("gallery"); },
    pickPhoto() { loadThumbs("pickPhoto"); },
};

async function getPhotoData(id) {
    if (S.photoCache.has(id)) return S.photoCache.get(id);
    const res = await api("getPhoto", { id });
    S.photoCache.set(id, res.data);
    return res.data;
}

async function getAttachmentData(id) {
    if (S.attachCache.has(id)) return S.attachCache.get(id);
    const res = await api("getAttachment", { id });
    S.attachCache.set(id, res.data);
    return res.data;
}

// ---------------------------------------------------------------------------
// Actions (clicks)
// ---------------------------------------------------------------------------

async function startCall(number) {
    if (!/^\d{3}-\d{4}$/.test(number)) return toast("Enter a full number like 555-1234");
    if (S.call) return toast("You are already in a call");
    try {
        const res = await api("startCall", { number });
        if (res.status === "calling") {
            S.call = { state: "calling", number };
            go("call");
        } else if (res.status === "busy") {
            toast("Line busy");
        } else {
            toast("No answer - the phone is off");
        }
    } catch (e) { toast(e.message); }
}

// Full-screen photo: the phone turns sideways (landscape) and the photo fills the screen.
// Tap it, Backspace or Escape to turn the phone back.
function viewerOpen() { return document.body.classList.contains("landscape"); }
function closeViewer() {
    document.body.classList.remove("landscape");
    $("viewer").classList.remove("show");
}

const ACTIONS = {
    viewPhoto(d, el) {
        if (!el || !el.src) return;
        $("viewerImg").src = el.src;
        $("viewer").classList.add("show");
        document.body.classList.add("landscape");
    },
    closeViewer() { closeViewer(); },
    jobApply(d) { go("jobApply", { job: d.job }); },
    // Work app
    workInbox() { go("workInbox"); },
    workStaff() { go("workStaff"); },
    workApps() { go("workApps"); },
    workRead(d) { go("workMail", { id: Number(d.id) }); },
    workOpenApp(d) { go("workApp", { id: Number(d.id) }); },
    workCompose() { S.workDraft = { to: "", subject: "", body: "" }; go("workCompose"); },
    workReply(d) {
        const subj = d.subject ? (/^re:/i.test(d.subject) ? d.subject : "Re: " + d.subject) : "";
        S.workDraft = { to: d.to || "", subject: subj, body: "" };
        go("workCompose");
    },
    async workSendMail(d, el) {
        const to = $("workTo").value.trim(), subject = $("workSubject").value.trim(), body = $("workBody").value.trim();
        if (!to || !subject || !body) return toast("Fill in address, subject and text");
        if (el) el.disabled = true;
        try {
            await api("workSend", { to, subject, body });
            S.workDraft = { to: "", subject: "", body: "" };
            toast("Sent");
            back();
        } catch (e) { toast(e.message); if (el) el.disabled = false; }
    },
    async workDeleteMail(d) {
        try { await api("workDelete", { id: Number(d.id) }); toast("Deleted"); back(); } catch (e) { toast(e.message); }
    },
    async workAppAction(d, el) {
        const note = $("appNote") ? $("appNote").value.trim() : "";
        if (el) el.disabled = true;
        try {
            const res = await api("workAppAction", { id: Number(d.id), action: d.act, note });
            toast(res.message || "Done");
            render();
        } catch (e) { toast(e.message); if (el) el.disabled = false; }
    },
    async sendJobApp(d, el) {
        const role = $("jobRole") ? $("jobRole").value : "";
        const branch = $("jobBranch") ? Number($("jobBranch").value) : 0;
        const email = $("jobEmail").value.trim();
        const reason = $("jobReason").value.trim();
        if (!role) return toast("Choose a position");
        if (!/^[\w.\-]+@[\w.\-]+$/.test(email)) return toast("Enter a valid e-mail address");
        if (reason.length < 10) return toast("Tell them why you want the job (at least 10 characters)");
        if (el) el.disabled = true;
        try {
            await api("jobApply", { job: d.job, branch, role, email, reason });
            toast("Application sent to the branch manager");
            back();
        } catch (e) {
            toast(e.message);
            if (el) el.disabled = false;
        }
    },
    back,
    openApp(d) {
        if (d.app === "phone") S.dial = "";
        go(d.app);
    },
    phoneTab(d) { S.view = "phone"; S.params = { tab: d.tab }; render(); },
    dialKey(d) { if (S.dial.length < 7) { S.dial += d.key; render(); } },
    dialDelete() { S.dial = S.dial.slice(0, -1); render(); },
    dialCall() { startCall(formatDial(S.dial)); },
    call(d) { startCall(d.number); },

    async answerCall() {
        try { await api("answerCall"); } catch (e) { toast(e.message); }
    },
    async endCall() {
        try { await api("endCall"); } catch (e) {}
    },

    newMessage() { go("newMessage"); },
    startThread() {
        const n = $("newNumber").value.trim();
        if (!/^\d{3}-\d{4}$/.test(n)) return toast("Enter a number like 555-1234");
        ACTIONS.openThread({ number: n });
    },
    openThread(d) {
        S.msgDraft = "";
        if (S.attach && S.attach.target === "thread") S.attach = null;
        go("thread", { number: d.number });
    },
    async sendMessage(d) {
        const input = $("msgInput");
        const body = input.value.trim();
        const photoId = S.attach && S.attach.target === "thread" ? S.attach.photoId : null;
        if (!body && !photoId) return;
        input.disabled = true;
        try {
            await api("sendMessage", { number: d.number, body, photoId });
            S.msgDraft = "";
            if (photoId) S.attach = null;
            render();
        } catch (e) {
            toast(e.message);
            input.disabled = false;
        }
    },

    pickPhoto(d) { go("pickPhoto", { target: d.target }); },
    choosePhoto(d) {
        S.attach = { photoId: Number(d.id), target: d.target };
        back();
    },
    clearAttach() { S.attach = null; render(); },
    viewAttachment(d) { go("attachment", { id: Number(d.id) }); },
    async saveAttachment(d) {
        try {
            const res = await api("saveAttachment", { id: Number(d.id) });
            if (res.id) S.photoCache.set(res.id, S.attachCache.get(Number(d.id)));
            toast("Saved to Gallery");
        } catch (e) { toast(e.message); }
    },
    async deleteThumb(d, el) {
        // first click asks, second click deletes
        if (!el.classList.contains("confirm")) {
            el.classList.add("confirm");
            el.textContent = "Delete?";
            setTimeout(() => { el.classList.remove("confirm"); el.textContent = "🗑"; }, 2500);
            return;
        }
        try {
            await api("deletePhoto", { id: Number(d.id) });
            S.photoCache.delete(Number(d.id));
            render();
        } catch (e) { toast(e.message); }
    },

    addContact() { go("addContact"); },
    async saveContact() {
        const name = $("contactName").value.trim();
        const number = $("contactNumber").value.trim();
        if (!name) return toast("Enter a name");
        if (!/^\d{3}-\d{4}$/.test(number)) return toast("Number must look like 555-1234");
        try {
            await api("addContact", { name, number });
            await loadContacts();
            back();
        } catch (e) { toast(e.message); }
    },
    async deleteContact(d) {
        try { await api("deleteContact", { id: Number(d.id) }); render(); } catch (e) { toast(e.message); }
    },

    composeMail() {
        S.mailDraft = { to: "", subject: "", body: "" };
        if (S.attach && S.attach.target === "mail") S.attach = null;
        go("composeMail");
    },
    readMail(d) { go("readMail", { id: Number(d.id) }); },
    replyMail(d) {
        const subject = d.subject.startsWith("Re: ") ? d.subject : "Re: " + d.subject;
        S.mailDraft = { to: d.to, subject, body: "" };
        if (S.attach && S.attach.target === "mail") S.attach = null;
        go("composeMail");
    },
    async sendMail() {
        const to = $("mailTo").value.trim();
        const subject = $("mailSubject").value.trim();
        const body = $("mailBody").value.trim();
        const photoId = S.attach && S.attach.target === "mail" ? S.attach.photoId : null;
        if (!to || !subject) return toast("Fill in the address and subject");
        if (!body && !photoId) return toast("Write something or attach a photo");
        try {
            await api("sendMail", { to, subject, body, photoId });
            S.mailDraft = { to: "", subject: "", body: "" };
            if (photoId) S.attach = null;
            toast("Mail sent");
            back();
        } catch (e) { toast(e.message); }
    },
    async deleteMail(d) {
        try { await api("deleteMail", { id: Number(d.id) }); back(); } catch (e) { toast(e.message); }
    },

    openCamera() {
        if (inGame) Events.Call("qb-core:phone:camera", []);
    },
    openPhoto(d) { go("photo", { id: Number(d.id) }); },
    async deletePhoto(d) {
        try {
            await api("deletePhoto", { id: Number(d.id) });
            S.photoCache.delete(Number(d.id));
            back();
        } catch (e) { toast(e.message); }
    },
    bankTransferView() { go("bankTransfer"); },
    investView() { go("invest"); },
    async investBuy() {
        const choice = $("invProduct").value;
        const amount = parseInt($("invAmount").value, 10);
        if (!amount || amount < 1) return toast("Enter an amount");
        const [product, days] = choice.split(":");
        try {
            const res = await api("investBuy", { product, amount, days: Number(days || 0) });
            toast(res.message || "Invested");
            render();
        } catch (e) { toast(e.message); }
    },
    async investSell(d) {
        try {
            const res = await api("investSell", { id: Number(d.id) });
            toast(res.message || "Cashed out");
            render();
        } catch (e) { toast(e.message); }
    },
    async bankSend() {
        const to = $("bankTo").value.trim().toUpperCase();
        const amount = parseInt($("bankAmount").value, 10);
        const note = $("bankNote").value.trim();
        if (!to) return toast("Enter a citizen ID");
        if (!amount || amount < 1) return toast("Enter an amount");
        try {
            const res = await api("bankTransfer", { to, amount, note });
            toast(res.message || "Sent");
            back();
        } catch (e) { toast(e.message); }
    },
};

document.addEventListener("click", (e) => {
    const go_ = e.target.closest("[data-go]");
    if (go_) {
        S.view === "browser" ? (S.stack.push({ view: S.view, params: S.params }), S.params = { address: go_.dataset.go }, render())
            : go("browser", { address: go_.dataset.go });
        return;
    }
    const el = e.target.closest("[data-action]");
    if (el && ACTIONS[el.dataset.action]) ACTIONS[el.dataset.action](el.dataset, el);
});

$("homeBtn").addEventListener("click", home);

// Typing in a text box: the game must not get the keys (so "w" does not walk you forward).
// Outside text boxes the game keeps the keyboard, so you can walk with the phone out.
function isTextBox(el) { return el && (el.tagName === "INPUT" || el.tagName === "TEXTAREA" || el.isContentEditable); }
document.addEventListener("focusin", (e) => { if (inGame && isTextBox(e.target)) Events.Call("qb-core:phone:typing", [true]); });
document.addEventListener("focusout", (e) => { if (inGame && isTextBox(e.target)) Events.Call("qb-core:phone:typing", [false]); });
// Mouse pointer on the phone: the game gets no input (a click on the phone would also be a punch
// in the game). Move the pointer off the phone to walk with it out.
let pointerOnPhone = false;
function setPointerOnPhone(on) {
    if (on === pointerOnPhone) return;
    pointerOnPhone = on;
    if (inGame) Events.Call("qb-core:phone:pointer", [on]);
}
// mouseover also fires when the phone opens under a pointer that is already there
$("phone").addEventListener("mouseover", () => setPointerOnPhone(true));
$("phone").addEventListener("mouseleave", () => setPointerOnPhone(false));

// Keep what you typed when you leave to pick a photo
document.addEventListener("input", (e) => {
    const id = e.target.id;
    if (id === "msgInput") S.msgDraft = e.target.value;
    else if (id === "mailTo") S.mailDraft.to = e.target.value;
    else if (id === "mailSubject") S.mailDraft.subject = e.target.value;
    else if (id === "mailBody") S.mailDraft.body = e.target.value;
    else if (id === "workTo") S.workDraft.to = e.target.value;
    else if (id === "workSubject") S.workDraft.subject = e.target.value;
    else if (id === "workBody") S.workDraft.body = e.target.value;
});

document.addEventListener("keydown", (e) => {
    if (!S.isOpen) return;
    const typing = e.target.tagName === "INPUT" || e.target.tagName === "TEXTAREA";
    // ignore key-repeat and the first moments after opening (the Up press that opened the phone)
    const justOpened = Date.now() - (S.openedAt || 0) < 400;
    // full-screen photo open: Escape / Backspace / Up only turn the phone back
    if (viewerOpen() && (e.key === "Escape" || e.key === "Backspace" || e.key === "ArrowUp")) {
        e.preventDefault();
        closeViewer();
        return;
    }
    if (!e.repeat && !justOpened && (e.key === "Escape" || (e.key === "ArrowUp" && !typing))) {
        e.preventDefault();
        if (inGame) Events.Call("qb-core:phone:close", []);
        return;
    }
    if (e.key === "Enter" && e.target.id === "msgInput") {
        const btn = document.querySelector('[data-action="sendMessage"]');
        if (btn) ACTIONS.sendMessage(btn.dataset);
    }
    if (S.view === "phone" && !typing && /^[0-9]$/.test(e.key)) ACTIONS.dialKey({ key: e.key });
    if (S.view === "phone" && !typing && e.key === "Backspace") ACTIONS.dialDelete();
});

// ---------------------------------------------------------------------------
// Camera (screen capture -> JPEG -> server -> SQLite)
// ---------------------------------------------------------------------------

function setCameraHint(text) {
    $("cameraHint").innerHTML = text;
}
let camSide = "back";
const DEFAULT_HINT = () => `<b>${camSide === "front" ? "FRONT CAMERA (selfie)" : "BACK CAMERA"}</b> &nbsp;·&nbsp; ENTER = take photo &nbsp;·&nbsp; F = flip camera &nbsp;·&nbsp; MOUSE / ARROWS = aim &nbsp;·&nbsp; WHEEL / PGUP / PGDN = zoom &nbsp;·&nbsp; BACKSPACE = back to phone`;

async function startCapture() {
    if (S.capture) return true;
    let stream = null;
    try {
        stream = await navigator.mediaDevices.getDisplayMedia({ video: { frameRate: 15 }, audio: false });
    } catch (e1) {
        try {
            // older Chromium way of capturing the desktop
            stream = await navigator.mediaDevices.getUserMedia({
                audio: false,
                video: { mandatory: { chromeMediaSource: "desktop", maxFrameRate: 15 } },
            });
        } catch (e2) {
            setCameraHint(`Can't capture the screen (${esc(e1.name || e1.message)}).<br>
                Enable "Allow Screen Sharing (Video)" in the HappinessMP launcher. BACKSPACE = back`);
            return false;
        }
    }
    const video = $("captureVideo");
    video.srcObject = stream;
    try { await video.play(); } catch (e) {}
    S.capture = stream;
    return true;
}

function stopCapture() {
    if (S.capture) S.capture.getTracks().forEach((t) => t.stop());
    S.capture = null;
    $("captureVideo").srcObject = null;
}

// Screen sharing captures the whole desktop. In windowed mode that is more than the game, so we
// show pink squares in the 4 corners of our page (which covers exactly the game picture), grab
// one frame and look for them: their outer edges are the game's area in the capture.
// Returns { x, y, w, h } in capture pixels, or null (not found -> use the whole capture).
async function findGameArea(video) {
    const vw = video.videoWidth, vh = video.videoHeight;
    if (!vw || !vh) return null;
    document.body.classList.add("calibrating");
    await nextFrame(); await nextFrame(); await nextFrame();
    await sleep(200);
    const c = document.createElement("canvas");
    c.width = vw;
    c.height = vh;
    const ctx = c.getContext("2d", { willReadFrequently: true });
    ctx.drawImage(video, 0, 0, vw, vh);
    document.body.classList.remove("calibrating");

    const px = ctx.getImageData(0, 0, vw, vh).data;
    let minX = vw, minY = vh, maxX = -1, maxY = -1, hits = 0;
    for (let y = 0; y < vh; y += 2) {          // every 2nd pixel is enough for 28 px squares
        let i = (y * vw) * 4;
        for (let x = 0; x < vw; x += 2, i += 8) {
            if (px[i] > 200 && px[i + 1] < 80 && px[i + 2] > 200) { // pink (survives video compression)
                hits++;
                if (x < minX) minX = x;
                if (x > maxX) maxX = x;
                if (y < minY) minY = y;
                if (y > maxY) maxY = y;
            }
        }
    }
    const w = maxX - minX + 2, h = maxY - minY + 2;
    // need all 4 corners: a real window area, not one stray pink thing on the desktop
    if (hits < 40 || w < 200 || h < 150) return null;
    return { x: minX, y: minY, w: Math.min(w, vw - minX), h: Math.min(h, vh - minY) };
}

async function shoot() {
    if (S.shooting) return;
    if (!S.capture && !(await startCapture())) return;
    S.shooting = true;

    const video = $("captureVideo");
    const area = await findGameArea(video); // only the game, also in windowed mode

    // hide everything of ours, wait until the capture has a clean frame
    document.body.classList.add("capturing");
    await nextFrame(); await nextFrame(); await nextFrame();
    await sleep(200);

    const canvas = $("captureCanvas");
    const vw = video.videoWidth || 1280, vh = video.videoHeight || 720;
    const src = area || { x: 0, y: 0, w: vw, h: vh };
    const w = Math.min(1280, src.w), h = Math.round((src.h * w) / src.w);
    canvas.width = w;
    canvas.height = h;
    canvas.getContext("2d").drawImage(video, src.x, src.y, src.w, src.h, 0, 0, w, h);
    document.body.classList.remove("capturing");

    let quality = 0.75;
    let data = canvas.toDataURL("image/jpeg", quality);
    while (data.length > 550000 && quality > 0.35) {
        quality -= 0.1;
        data = canvas.toDataURL("image/jpeg", quality);
    }

    const flash = $("cameraFlash");
    flash.classList.add("on");
    setTimeout(() => flash.classList.remove("on"), 30);
    setCameraHint("Saving photo...");

    try {
        const res = await api("savePhoto", { data });
        S.photoCache.set(res.id, data);
        setCameraHint("✓ Photo saved to Gallery");
    } catch (e) {
        setCameraHint("✗ " + esc(e.message));
    }
    setTimeout(() => setCameraHint(DEFAULT_HINT()), 1800);
    S.shooting = false;
}

// ---------------------------------------------------------------------------
// Push events from the server
// ---------------------------------------------------------------------------

function onPush(kind, data) {
    switch (kind) {
        case "message": {
            const from = contactName(data.sender);
            if (S.isOpen && S.view === "thread" && S.params.number === data.sender) {
                render(); // reloading also marks it read
            } else {
                S.unreadMsgs++;
                showBanner(`💬 ${from}`, data.body || "📷 Photo");
                if (S.view === "home") render();
            }
            break;
        }
        case "workMail":
            S.unreadWork++;
            showBanner(`💼 ${data.sender}`, data.subject);
            if (S.view === "home") render();
            break;
        case "mail":
            S.unreadMail++;
            showBanner(`✉️ ${data.sender}`, data.subject);
            if (S.view === "home") render();
            break;
        case "incomingCall":
            S.call = { state: "ringing", number: data.number, name: data.name };
            // the phone opens by itself (client/phone.lua); the banner is only for when it can't
            if (S.isOpen) go("call");
            else {
                const saved = contactName(data.number);
                showBanner(`📞 ${saved !== data.number ? saved : (data.name || data.number)}`, "Incoming call - press ↑ to answer", true);
            }
            break;
        case "callStarted":
            if (!S.call) S.call = { number: data.number };
            S.call.state = "active";
            S.call.startedAt = Date.now();
            if (S.view === "call") render();
            break;
        case "bank":
            showBanner("🏦 Bank", `${data.from} sent you ${money(data.amount)}`);
            if (S.isOpen && S.view === "bank") render();
            break;
        case "callEnded":
            S.call = null;
            hideBanner();
            if (S.isOpen) toast(data.reason || "Call ended");
            if (S.view === "call") back();
            break;
    }
}

// call timer
setInterval(() => {
    if (S.view === "call" && S.call && S.call.state === "active") {
        const el = $("callStatus");
        if (el) {
            const s = Math.floor((Date.now() - S.call.startedAt) / 1000);
            el.textContent = `${String(Math.floor(s / 60)).padStart(2, "0")}:${String(s % 60).padStart(2, "0")}`;
        }
    }
}, 1000);

// clock
function tick() { $("clock").textContent = new Date().toTimeString().slice(0, 5); }
tick();
setInterval(tick, 10000);

// ---------------------------------------------------------------------------
// Events from Lua
// ---------------------------------------------------------------------------

async function loadMe() {
    try { S.me = await api("init"); } catch (e) {}
}

if (inGame) {
    Events.Subscribe("reply", onReply);

    Events.Subscribe("push", (kind, json) => {
        let data = {};
        try { data = JSON.parse(json); } catch (e) {}
        onPush(kind, data);
    });

    Events.Subscribe("open", async () => {
        S.isOpen = true;
        S.openedAt = Date.now();
        pointerOnPhone = false;
        setTimeout(() => setPointerOnPhone($("phone").matches(":hover")), 50);
        clearTimeout(bannerTimer);
        document.body.classList.remove("peek");
        document.body.classList.add("open");
        if (!S.me.number) await loadMe();
        await loadContacts();
        if (S.call && S.call.state === "ringing" && S.view !== "call") go("call");
        else render();
        refreshBadges();
    });

    Events.Subscribe("closed", () => {
        S.isOpen = false;
        closeViewer();
        pointerOnPhone = false;
        document.body.classList.remove("open");
    });

    Events.Subscribe("cameraOpen", async () => {
        document.body.classList.remove("open", "peek");
        document.body.classList.add("camera-mode");
        S.isOpen = false;
        setCameraHint(DEFAULT_HINT());
        await startCapture();
    });

    Events.Subscribe("cameraShoot", () => shoot());

    Events.Subscribe("cameraSide", (side) => {
        camSide = side === "front" ? "front" : "back";
        if (!S.shooting) setCameraHint(DEFAULT_HINT());
    });

    Events.Subscribe("cameraClosed", () => {
        stopCapture();
        document.body.classList.remove("camera-mode");
        S.view = "gallery";
        S.params = {};
        S.stack = [{ view: "home", params: {} }];
    });

    loadMe();
} else {
    // Opened in a normal browser: show the phone with fake data
    document.body.classList.add("open");
    S.isOpen = true;
    S.me = { number: "555-0100", email: "john.doe@lcmail.net", name: "John Doe" };
    render();
}

function mockApi(action) {
    switch (action) {
        case "init": return S.me;
        case "getContacts": return { list: [{ id: 1, name: "Jane Roe", number: "555-0199" }] };
        case "getConversations": return { list: [{ number: "555-0199", last: "See you at the diner", time: Date.now() / 1000, unread: 1 }] };
        case "getMessages": return { list: [{ sender: "555-0199", receiver: "555-0100", body: "See you at the diner", created_at: Date.now() / 1000 }] };
        case "getMails": return { list: [{ id: 1, sender: "welcome@lcmail.net", subject: "Welcome to LC Mail", is_read: 0, created_at: Date.now() / 1000 }] };
        case "readMail": return { id: 1, sender: "welcome@lcmail.net", subject: "Welcome to LC Mail", body: "Hello!", created_at: Date.now() / 1000 };
        case "getCalls": return { me: "555-0100", list: [] };
        case "getPhotos": return { list: [] };
        case "bankInfo": return { name: "John Doe", citizenid: "ABC12345", balance: 5000, cash: 500,
            list: [], history: [{ description: "Welcome to Liberty City", amount: 5000, created_at: Date.now() / 1000 }] };
        default: return {};
    }
}

// Push-to-talk (N) while the phone is open: hold to let the people next to you hear you
// (also during a call - otherwise only the caller hears you). Not while typing.
let pttDown = false;
const pttSend = (held) => { if (inGame) Events.Call("qb-core:phone:ptt", [held]); };
document.addEventListener("keydown", (e) => {
    const typing = e.target.tagName === "INPUT" || e.target.tagName === "TEXTAREA";
    if (S.isOpen && !pttDown && (e.key === "n" || e.key === "N") && !typing) { pttDown = true; pttSend(true); }
});
document.addEventListener("keyup", (e) => {
    if (pttDown && (e.key === "n" || e.key === "N")) { pttDown = false; pttSend(false); }
});
window.addEventListener("blur", () => { if (pttDown) { pttDown = false; pttSend(false); } });
