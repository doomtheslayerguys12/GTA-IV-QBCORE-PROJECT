// Heist minigames + progress bar. The result goes back to Lua; the server decides what happens.

const inGame = typeof Events !== "undefined";
const $ = (id) => document.getElementById(id);

let active = null; // "lockpick" | "hack" | null
let timers = [];

function send(name, args) {
    if (inGame) Events.Call(name, args);
    else console.log(name, args);
}

function clearTimers() {
    timers.forEach((t) => { clearTimeout(t); clearInterval(t); cancelAnimationFrame(t); });
    timers = [];
}

function hideGames() {
    clearTimers();
    active = null;
    $("lockpick").classList.add("hidden");
    $("hack").classList.add("hidden");
}

function finish(result) {
    if (!active) return;
    hideGames();
    send("qb-core:heist:result", [result]); // true, false or "cancel"
}

function dots(el, total, done) {
    el.innerHTML = "";
    for (let i = 0; i < total; i++) {
        const s = document.createElement("span");
        if (i < done) s.className = "done";
        el.appendChild(s);
    }
}

// ---------------------------------------------------------------- Lockpick
const LP_ROUNDS = 3;
let lp = null;

function lpRound() {
    const width = 18 - lp.round * 4; // zone gets smaller: 18%, 14%, 10%
    lp.zoneStart = 10 + Math.random() * (80 - width);
    lp.zoneEnd = lp.zoneStart + width;
    $("lpZone").style.left = lp.zoneStart + "%";
    $("lpZone").style.width = width + "%";
    lp.speed = 55 + lp.round * 25; // % per second
    lp.pos = 0;
    lp.dir = 1;
    lp.last = performance.now();
    lp.locked = false;
    dots($("lpPins"), LP_ROUNDS, lp.round);
}

function lpFrame(now) {
    if (active !== "lockpick") return;
    const dt = (now - lp.last) / 1000;
    lp.last = now;
    if (!lp.locked) {
        lp.pos += lp.dir * lp.speed * dt;
        if (lp.pos >= 100) { lp.pos = 100; lp.dir = -1; }
        if (lp.pos <= 0) { lp.pos = 0; lp.dir = 1; }
        $("lpPin").style.left = lp.pos + "%";
    }
    timers.push(requestAnimationFrame(lpFrame));
}

function lpTry() {
    if (!lp || lp.locked) return;
    lp.locked = true;
    const track = $("lpTrack");
    if (lp.pos >= lp.zoneStart && lp.pos <= lp.zoneEnd) {
        track.classList.add("hit");
        lp.round++;
        dots($("lpPins"), LP_ROUNDS, lp.round);
        timers.push(setTimeout(() => {
            track.classList.remove("hit");
            if (lp.round >= LP_ROUNDS) finish(true);
            else lpRound();
        }, 350));
    } else {
        track.classList.add("miss");
        timers.push(setTimeout(() => { track.classList.remove("miss"); finish(false); }, 600));
    }
}

function startLockpick() {
    hideGames();
    active = "lockpick";
    lp = { round: 0 };
    $("lockpick").classList.remove("hidden");
    window.focus(); // make sure the page gets the key presses
    lpRound();
    timers.push(requestAnimationFrame(lpFrame));
}

// ---------------------------------------------------------------- Hack
const HACK_ROUNDS = 2;
const HACK_CHARS = "ABCDEF0123456789";
let hk = null;

function hackRound() {
    const len = 5 + hk.round; // 5, then 6 characters
    hk.code = Array.from({ length: len }, () => HACK_CHARS[Math.floor(Math.random() * HACK_CHARS.length)]).join("");
    $("hackCode").textContent = hk.code;
    $("hackHint").textContent = "Memorise the code";
    const input = $("hackInput");
    input.value = "";
    input.disabled = true;
    $("hackTimer").style.width = "100%";
    dots($("hackRounds"), HACK_ROUNDS, hk.round);

    timers.push(setTimeout(() => {
        if (active !== "hack") return;
        $("hackCode").textContent = "*".repeat(len);
        $("hackHint").textContent = "Type the code";
        input.disabled = false;
        input.focus();
        const limit = 12000;
        const start = performance.now();
        const tick = setInterval(() => {
            const left = Math.max(0, 1 - (performance.now() - start) / limit);
            $("hackTimer").style.width = left * 100 + "%";
            if (left <= 0) { clearInterval(tick); finish(false); }
        }, 50);
        timers.push(tick);
    }, 3000));
}

function hackSubmit() {
    if (!hk) return;
    const input = $("hackInput");
    if (input.disabled) return;
    if (input.value.trim().toUpperCase() === hk.code) {
        clearTimers();
        hk.round++;
        dots($("hackRounds"), HACK_ROUNDS, hk.round);
        if (hk.round >= HACK_ROUNDS) finish(true);
        else hackRound();
    } else {
        finish(false);
    }
}

function startHack() {
    hideGames();
    active = "hack";
    hk = { round: 0 };
    $("hack").classList.remove("hidden");
    hackRound();
}

// ---------------------------------------------------------------- Passcode keypad
let kp = null; // { code, min, max }

function kpRender() {
    $("kpDisplay").textContent = kp.code.length ? "\u25CF ".repeat(kp.code.length).trim() : "- - - -";
}

function openKeypad(label, min, max) {
    hideGames();
    kp = { code: "", min: min || 4, max: max || 8 };
    $("kpTitle").textContent = String(label || "Vault door").toUpperCase();
    $("keypad").classList.remove("hidden");
    window.focus();
    kpRender();
}

function closeKeypad(code) {
    if (!kp) return;
    kp = null;
    $("keypad").classList.add("hidden");
    send("qb-core:heist:keypad", [code || ""]); // "" = cancelled
}

function kpPress(k) {
    if (!kp) return;
    if (k === "clear") kp.code = "";
    else if (k === "back") kp.code = kp.code.slice(0, -1);
    else if (k === "ok") { if (kp.code.length >= kp.min) closeKeypad(kp.code); return; }
    else if (/^\d$/.test(k) && kp.code.length < kp.max) kp.code += k;
    kpRender();
}

document.querySelectorAll("#kpGrid button").forEach((b) => {
    b.addEventListener("mousedown", (e) => { e.preventDefault(); kpPress(b.dataset.k); });
});

// ---------------------------------------------------------------- Progress bar
let progressTimer = null;

function showProgress(label, seconds) {
    clearInterval(progressTimer);
    $("progressLabel").textContent = label;
    $("progress").classList.remove("hidden");
    const start = performance.now();
    const total = Math.max(0.1, seconds) * 1000;
    progressTimer = setInterval(() => {
        const done = Math.min(1, (performance.now() - start) / total);
        $("progressFill").style.width = done * 100 + "%";
        const left = Math.ceil((total - (performance.now() - start)) / 1000);
        $("progressLabel").textContent = label + (left > 0 ? `  (${left}s)` : "");
        if (done >= 1) clearInterval(progressTimer);
    }, 100);
}

function hideProgress() {
    clearInterval(progressTimer);
    $("progress").classList.add("hidden");
    $("progressFill").style.width = "0";
}

// ---------------------------------------------------------------- Keys + events
// Lockpick: Space, E, Enter or a left click anywhere all work (keyCode for older browsers in the game)
function isLockpickKey(e) {
    const k = e.keyCode || e.which;
    return e.code === "Space" || e.key === " " || e.key === "Spacebar" || k === 32
        || e.key === "e" || e.key === "E" || k === 69
        || e.key === "Enter" || k === 13;
}

window.addEventListener("keydown", (e) => {
    if (kp) {
        const k = e.keyCode || e.which;
        e.preventDefault();
        if (e.key === "Escape" || k === 27) closeKeypad("");
        else if (e.key === "Enter" || k === 13) kpPress("ok");
        else if (e.key === "Backspace" || k === 8) kpPress("back");
        else if (/^\d$/.test(e.key)) kpPress(e.key);
        else if (k >= 96 && k <= 105) kpPress(String(k - 96)); // number pad
        else if (k >= 48 && k <= 57) kpPress(String(k - 48));
        return;
    }
    if (!active) return;
    if (e.key === "Escape" || e.keyCode === 27) { finish("cancel"); return; }
    if (active === "lockpick" && isLockpickKey(e)) {
        e.preventDefault();
        if (!e.repeat) lpTry(); // holding the key down doesn't count
    }
    if (active === "hack" && (e.key === "Enter" || e.keyCode === 13)) hackSubmit();
}, true);
window.addEventListener("mousedown", (e) => {
    if (active === "lockpick" && e.button === 0) lpTry();
}, true);

if (inGame) {
    Events.Subscribe("game", (type) => {
        if (type === "lockpick") startLockpick();
        else if (type === "hack") startHack();
    });
    Events.Subscribe("keypad", (label, min, max) => openKeypad(label, min, max));
    Events.Subscribe("progress", (label, seconds) => showProgress(label, seconds));
    Events.Subscribe("hideProgress", () => hideProgress());
    Events.Subscribe("stop", () => { hideGames(); hideProgress(); });
}
