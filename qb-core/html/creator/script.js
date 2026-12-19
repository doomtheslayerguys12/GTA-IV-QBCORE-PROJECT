// Character creator page. Every change is sent to client/character.lua, which changes the ped
// and sends back the new state (so the page always shows what the ped really wears).

const inGame = typeof Events !== "undefined";

const COMPONENT_NAMES = {
    0: "Head", 1: "Upper body", 2: "Lower body", 3: "Accessory", 4: "Hands",
    5: "Shoes", 6: "Jacket", 7: "Hair", 8: "Accessory 2", 10: "Face details",
};
const PROP_NAMES = { 0: "Hat", 1: "Glasses" };

const NAME_RULE = /^[A-Za-z][A-Za-z'\-]{1,15}$/;

let state = null;
let saving = false;

const $ = (id) => document.getElementById(id);

function send(name, args) {
    if (inGame) Events.Call(name, args || []);
}

function showMessage(text) {
    $("message").textContent = text || "";
}

// ---------- Rendering ----------

function stepper(label, valueText, onPrev, onNext, disabled) {
    const box = document.createElement("div");
    box.className = "stepper";

    const prev = document.createElement("button");
    prev.textContent = "‹";
    prev.disabled = disabled;
    prev.onclick = onPrev;

    const value = document.createElement("div");
    value.className = "value";
    value.innerHTML = `<small>${label}</small>${valueText}`;

    const next = document.createElement("button");
    next.textContent = "›";
    next.disabled = disabled;
    next.onclick = onNext;

    box.append(prev, value, next);
    return box;
}

function item(name, steppers) {
    const div = document.createElement("div");
    div.className = "item";
    div.innerHTML = `<div class="item-name">${name}</div>`;
    const grid = document.createElement("div");
    grid.className = "steppers";
    steppers.forEach((s) => grid.appendChild(s));
    div.appendChild(grid);
    return div;
}

function render() {
    if (!state) return;

    document.querySelectorAll("#genderToggle button").forEach((b) =>
        b.classList.toggle("active", b.dataset.gender === state.gender));

    // Model selector (only if there is more than one model for this gender)
    const modelRow = $("modelRow");
    modelRow.innerHTML = "";
    if (state.modelCount > 1) {
        modelRow.appendChild(item("Model", [
            stepper("Ped", `${state.modelIndex} / ${state.modelCount}`,
                () => send("qb-core:creator:setModel", [state.gender, state.modelIndex - 1]),
                () => send("qb-core:creator:setModel", [state.gender, state.modelIndex + 1]), false),
        ]));
    }

    // Clothing / body components
    const comps = $("components");
    comps.innerHTML = "";
    (state.components || []).forEach((c) => {
        if (c.drawables <= 1 && c.textures <= 1) return; // nothing to choose
        comps.appendChild(item(COMPONENT_NAMES[c.id] || `Component ${c.id}`, [
            stepper("Style", `${c.drawable + 1} / ${c.drawables}`,
                () => send("qb-core:creator:setComponent", [c.id, c.drawable - 1, 0]),
                () => send("qb-core:creator:setComponent", [c.id, c.drawable + 1, 0]),
                c.drawables <= 1),
            stepper("Color", `${c.texture + 1} / ${Math.max(c.textures, 1)}`,
                () => send("qb-core:creator:setComponent", [c.id, c.drawable, c.texture - 1]),
                () => send("qb-core:creator:setComponent", [c.id, c.drawable, c.texture + 1]),
                c.textures <= 1),
        ]));
    });

    // Props (hat, glasses)
    const props = $("props");
    props.innerHTML = "";
    (state.props || []).forEach((p) => {
        if (p.props <= 0) return;
        const none = p.prop < 0;
        props.appendChild(item(PROP_NAMES[p.id] || `Prop ${p.id}`, [
            stepper("Style", none ? "None" : `${p.prop + 1} / ${p.props}`,
                () => send("qb-core:creator:setProp", [p.id, p.prop - 1, 0]),
                () => send("qb-core:creator:setProp", [p.id, p.prop + 1, 0]), false),
            stepper("Color", none ? "-" : `${p.texture + 1} / ${Math.max(p.textures, 1)}`,
                () => send("qb-core:creator:setProp", [p.id, p.prop, p.texture - 1]),
                () => send("qb-core:creator:setProp", [p.id, p.prop, p.texture + 1]),
                none || p.textures <= 1),
        ]));
    });
}

// ---------- Controls ----------

document.querySelectorAll("#genderToggle button").forEach((b) => {
    b.onclick = () => {
        if (state && state.gender === b.dataset.gender) return;
        send("qb-core:creator:setModel", [b.dataset.gender, 1]);
    };
});

$("randomBtn").onclick = () => send("qb-core:creator:randomize");

document.querySelectorAll(".views button").forEach((b) => {
    b.onclick = () => {
        document.querySelectorAll(".views button").forEach((x) => x.classList.toggle("active", x === b));
        send("qb-core:creator:camera", [b.dataset.view]);
    };
});

$("rotate").oninput = (e) => send("qb-core:creator:rotate", [Number(e.target.value)]);

$("saveBtn").onclick = () => {
    if (saving) return;
    const firstname = $("firstname").value.trim();
    const lastname = $("lastname").value.trim();
    const birthdate = $("birthdate").value;
    const nationality = $("nationality").value;

    if (!NAME_RULE.test(firstname) || !NAME_RULE.test(lastname)) {
        return showMessage("First and last name: 2-16 letters");
    }
    if (!/^\d{4}-\d{2}-\d{2}$/.test(birthdate)) {
        return showMessage("Please pick a date of birth");
    }
    if (!nationality) {
        return showMessage("Please choose a nationality");
    }

    showMessage("");
    saving = true;
    $("saveBtn").disabled = true;
    $("saveBtn").textContent = "Creating...";
    send("qb-core:creator:save", [firstname, lastname, birthdate, nationality]);

    if (!inGame) setTimeout(() => { saving = false; $("saveBtn").disabled = false; $("saveBtn").textContent = "Create character"; showMessage("Preview mode: not connected to the game"); }, 400);
};

// ---------- Messages from Lua ----------

function setCountries(list) {
    const sel = $("nationality");
    const keep = sel.value;
    sel.innerHTML = `<option value="">Choose a country...</option>`;
    list.forEach((c) => {
        const o = document.createElement("option");
        o.value = c;
        o.textContent = c;
        sel.appendChild(o);
    });
    sel.value = keep;
}

if (inGame) {
    Events.Subscribe("countries", (json) => {
        try {
            const v = JSON.parse(json);
            setCountries(Array.isArray(v) ? v : Object.values(v || {}));
        } catch (e) {}
    });

    Events.Subscribe("setState", (json) => {
        try {
            state = typeof json === "string" ? JSON.parse(json) : json;
        } catch (e) {
            console.error("Bad creator state", e);
            return;
        }
        // Make sure lists are arrays even if they arrive as objects
        const toArray = (v) => Array.isArray(v) ? v : Object.values(v || {});
        state.components = toArray(state.components);
        state.props = toArray(state.props);
        render();
    });

    Events.Subscribe("error", (text) => {
        saving = false;
        $("saveBtn").disabled = false;
        $("saveBtn").textContent = "Create character";
        showMessage(text);
    });
} else {
    // Opened in a normal browser: fake data so the layout can be checked
    state = {
        gender: "male", modelIndex: 1, modelCount: 1,
        components: [0, 1, 2, 3, 4, 5, 6, 7, 8, 10].map((id) => ({ id, drawable: 0, texture: 0, drawables: 5, textures: 3 })),
        props: [{ id: 0, prop: -1, texture: 0, props: 4, textures: 0 }, { id: 1, prop: -1, texture: 0, props: 3, textures: 0 }],
    };
    render();
    setCountries(["United States", "Canada", "United Kingdom"]);
}
