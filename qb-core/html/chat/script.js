// Chat box: T opens it (client/chat.lua), Enter sends, Esc closes.
// The button left of the input switches channel (Global, or Bank for bank staff).

const $ = (id) => document.getElementById(id);
const inGame = typeof Events !== "undefined";

const MAX_LINES = 100;
const FADE_MS = 12000; // closed: the list fades out this long after the last message
const LABELS = { global: "Global", bank: "Bank", local: "Local", ooc: "OOC", pm: "PM" };
const NAME_COLOURS = ["#5fd3a0", "#f0a03a", "#e05a5a", "#5aa9ff", "#d68cff", "#ffd75a", "#4fd1d9", "#ff8fb1"];

let channels = ["global"];
let channel = "global";
let fadeTimer = null;
const history = [];
let historyPos = -1;

function esc(s) {
    return String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}

// the same player always gets the same name colour
function nameColour(key) {
    let h = 0;
    for (const ch of String(key || "")) h = (h * 31 + ch.charCodeAt(0)) >>> 0;
    return NAME_COLOURS[h % NAME_COLOURS.length];
}

function wake() {
    $("chat").classList.remove("idle");
    clearTimeout(fadeTimer);
    fadeTimer = setTimeout(() => $("chat").classList.add("idle"), FADE_MS);
}

function addLine(m) {
    const line = document.createElement("div");
    const tag = m.tag || "system";
    line.className = "line " + tag;
    let html = "";
    if (LABELS[tag]) html += `<span class="tag ${tag}">${LABELS[tag]}</span>`;
    if (m.name) html += `<span class="name" style="color:${nameColour(m.key || m.name)}">${esc(m.name)}:</span>`;
    html += `<span class="text">${esc(m.text)}</span>`;
    line.innerHTML = html;
    const box = $("messages");
    const atBottom = box.scrollTop + box.clientHeight >= box.scrollHeight - 30;
    box.appendChild(line);
    while (box.children.length > MAX_LINES) box.removeChild(box.firstChild);
    if (atBottom || !document.body.classList.contains("open")) box.scrollTop = box.scrollHeight;
    wake();
}

function showChannel() {
    const btn = $("channel");
    btn.textContent = LABELS[channel] || channel;
    btn.className = "channel " + channel + (channels.length < 2 ? " single" : "");
    $("input").className = channel;
}

$("channel").addEventListener("click", () => {
    if (channels.length < 2) return;
    channel = channels[(channels.indexOf(channel) + 1) % channels.length];
    showChannel();
    $("input").focus();
});

function close() {
    $("input").value = "";
    historyPos = -1;
    if (inGame) Events.Call("qb-core:chat:close", []);
}

$("input").addEventListener("keydown", (e) => {
    if (e.key === "Escape") {
        e.preventDefault();
        close();
    } else if (e.key === "Enter") {
        e.preventDefault();
        const text = $("input").value.trim();
        $("input").value = "";
        historyPos = -1;
        if (text) {
            history.unshift(text);
            if (history.length > 30) history.pop();
        }
        if (inGame) Events.Call("qb-core:chat:send", [channel, text]);
    } else if (e.key === "ArrowUp" && history.length) {
        // earlier messages, like a terminal
        e.preventDefault();
        historyPos = Math.min(historyPos + 1, history.length - 1);
        $("input").value = history[historyPos];
    } else if (e.key === "ArrowDown") {
        e.preventDefault();
        historyPos = Math.max(historyPos - 1, -1);
        $("input").value = historyPos >= 0 ? history[historyPos] : "";
    } else if (e.key === "Tab") {
        e.preventDefault();
        $("channel").click();
    }
});

if (inGame) {
    Events.Subscribe("msg", (json) => {
        let m = null;
        try { m = JSON.parse(json); } catch (e) {}
        if (m) addLine(m);
    });
    Events.Subscribe("channels", (json) => {
        let list = [];
        try { list = JSON.parse(json); } catch (e) {}
        if (!Array.isArray(list)) list = Object.values(list || {});
        channels = list.length ? list : ["global"];
        channel = channels[0]; // bank staff: Bank first
        showChannel();
    });
    Events.Subscribe("open", () => {
        document.body.classList.add("open");
        wake();
        clearTimeout(fadeTimer); // stays visible while open
        $("messages").scrollTop = $("messages").scrollHeight;
        // the key that opened the box must not end up in the input
        setTimeout(() => { $("input").value = ""; $("input").focus(); }, 30);
    });
    Events.Subscribe("close", () => {
        document.body.classList.remove("open");
        $("input").blur();
        wake();
    });
} else {
    // Opened in a normal browser: fake data to check the layout
    document.body.classList.add("open");
    channels = ["bank", "global"];
    channel = "bank";
    showChannel();
    [
        { tag: "global", name: "Melanie", text: "Welcome to the server", key: "Melanie" },
        { tag: "global", name: "Zak", text: "Anyone for a race?", key: "Zak" },
        { tag: "bank", name: "John Smith (Cashier)", text: "Customer at window 2", key: "John" },
        { tag: "action", text: "* John Smith opens the vault door" },
        { tag: "local", name: "Lea Park", text: "Hi all", key: "Lea" },
        { tag: "pm", name: "from Tom [3]", text: "meet me at the bank", key: "Tom" },
        { tag: "system", text: "Slow down - wait a moment before the next message" },
    ].forEach(addLine);
}

showChannel();
