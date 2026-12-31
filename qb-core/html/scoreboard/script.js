// Scoreboard: shown while Tab is held (client/scoreboard.lua), list from server/scoreboard.lua.

const $ = (id) => document.getElementById(id);
const inGame = typeof Events !== "undefined";

function esc(s) {
    return String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}

function pingClass(p) {
    if (p < 0) return "";
    if (p <= 80) return "ping-good";
    if (p <= 150) return "ping-ok";
    return "ping-bad";
}

function render(list) {
    if (!Array.isArray(list)) list = Object.values(list || {});
    $("count").textContent = list.length + (list.length === 1 ? " player" : " players");
    if (list.length === 0) {
        $("rows").innerHTML = '<tr class="empty"><td colspan="5">Nobody online</td></tr>';
        return;
    }
    $("rows").innerHTML = list.map((p) => {
        const ping = Number(p.ping);
        return `<tr class="${p.me ? "me" : ""}">
            <td class="id">${esc(p.id)}</td>
            <td class="name">${esc(p.username)}</td>
            <td class="num ${pingClass(ping)}">${ping >= 0 ? ping + " ms" : "-"}</td>
            <td class="job">${esc(p.job)}</td>
            <td class="num">${esc(p.level)}</td>
        </tr>`;
    }).join("");
}

if (inGame) {
    Events.Subscribe("list", (json) => {
        let list = [];
        try { list = JSON.parse(json); } catch (e) { list = []; }
        render(list);
    });
} else {
    // Opened in a normal browser: fake data to check the layout
    render([
        { id: 1, username: "chinesegod", ping: 32, job: "Bank Manager - Bank of Liberty", level: 4, me: true },
        { id: 2, username: "test2", ping: 120, job: "Cashier - Bank of Liberty", level: 1 },
        { id: 3, username: "someone", ping: 210, job: "Unemployed", level: 2 },
    ]);
}
