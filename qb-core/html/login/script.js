// Login / signup page logic. Sends input to the qb-core client script, which forwards it to the server.

const RULES = { userMin: 3, userMax: 16, passMin: 6, passMax: 64 };

let mode = "login";

const tabs = document.querySelectorAll(".tab");
const form = document.getElementById("authForm");
const userInput = document.getElementById("username");
const passInput = document.getElementById("password");
const confirmInput = document.getElementById("confirm");
const confirmRow = document.getElementById("confirmRow");
const message = document.getElementById("message");
const submitBtn = document.getElementById("submitBtn");

function showMessage(text, ok) {
    message.textContent = text || "";
    message.classList.toggle("ok", !!ok);
}

function setBusy(busy) {
    submitBtn.disabled = busy;
    submitBtn.textContent = busy ? "Please wait..." : (mode === "login" ? "Login" : "Create account");
}

function setMode(newMode) {
    mode = newMode;
    tabs.forEach(t => t.classList.toggle("active", t.dataset.mode === mode));
    confirmRow.classList.toggle("hidden", mode !== "signup");
    confirmInput.value = "";
    showMessage("");
    setBusy(false);
    userInput.focus();
}

tabs.forEach(t => t.addEventListener("click", () => setMode(t.dataset.mode)));

form.addEventListener("submit", (e) => {
    e.preventDefault();

    const username = userInput.value.trim();
    const password = passInput.value;

    if (username.length < RULES.userMin || username.length > RULES.userMax || !/^[A-Za-z0-9_]+$/.test(username)) {
        return showMessage(`Username must be ${RULES.userMin}-${RULES.userMax} letters, numbers or _`);
    }
    if (password.length < RULES.passMin || password.length > RULES.passMax) {
        return showMessage(`Password must be ${RULES.passMin}-${RULES.passMax} characters`);
    }
    if (mode === "signup" && password !== confirmInput.value) {
        return showMessage("Passwords do not match");
    }

    showMessage("");
    setBusy(true);

    if (typeof Events === "undefined") {
        // Opened in a normal browser for testing
        setTimeout(() => { setBusy(false); showMessage("Preview mode: not connected to the game", true); }, 400);
        return;
    }

    Events.Call(mode === "login" ? "qb-core:ui:login" : "qb-core:ui:signup", [username, password]);
});

// Result from the game: "signedUp" or "error" (on a successful login the UI is closed instead)
if (typeof Events !== "undefined") {
    Events.Subscribe("authResult", (action, text) => {
        if (action === "signedUp") {
            // Back to the Login tab with the new username filled in
            setMode("login");
            passInput.value = "";
            passInput.focus();
            showMessage(text, true);
            return;
        }
        setBusy(false);
        showMessage(text, false);
        passInput.select();
    });
}
