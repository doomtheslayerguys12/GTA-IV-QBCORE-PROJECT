// Proximity voice over WebRTC.
// - Lua sends "peers" every 200 ms: nearby players, distance, and their voice range.
// - We open a WebRTC audio connection to each player within reach (the lower server id makes the offer).
// - Volume of each player = how close they are compared to THEIR voice range.
// - Connection messages (offer/answer/ICE) go through Lua -> game server -> other player.

const inGame = typeof Events !== "undefined";

const CONNECT_MARGIN = 5;      // connect a bit before someone is audible (meters)
const DISCONNECT_MARGIN = 15;  // and keep the connection a bit after (avoid flapping)
const RETRY_AFTER_MS = 5000;   // wait before reconnecting after a failure
const TALK_THRESHOLD = 0.02;   // mic level (RMS) that counts as talking

let myId = null;
let iceServers = [];
let maxRange = 25;
let localStream = null;
let muted = false;
let pushToTalk = false;
let transmitting = true; // false = mic track disabled (muted, or push-to-talk not held)
let callPartner = null;  // server id of our phone call partner
let privateCall = false; // true = while in a call, only the partner gets our mic
let rangeName = "Normal", rangeDist = 10;
let audioCtx = null;
let localAnalyser = null;
let micError = null;

const peers = new Map();       // serverId -> peer state
const failedAt = new Map();    // serverId -> time of last failure

const $ = (id) => document.getElementById(id);

function log(text) {
    if (inGame) Events.Call("qb-core:voice:log", [String(text)]);
    else console.log("[voice]", text);
}

function sendSignal(to, msg) {
    if (inGame) Events.Call("qb-core:voice:signal", [to, JSON.stringify(msg)]);
}

function getAudioCtx() {
    if (!audioCtx) audioCtx = new (window.AudioContext || window.webkitAudioContext)();
    if (audioCtx.state === "suspended") audioCtx.resume().catch(() => {});
    return audioCtx;
}

function makeAnalyser(stream) {
    try {
        const ctx = getAudioCtx();
        const src = ctx.createMediaStreamSource(stream);
        const an = ctx.createAnalyser();
        an.fftSize = 512;
        src.connect(an); // not connected to the speakers: only used to measure the level
        return an;
    } catch (e) {
        return null;
    }
}

function level(analyser) {
    if (!analyser) return 0;
    const buf = new Uint8Array(analyser.fftSize);
    analyser.getByteTimeDomainData(buf);
    let sum = 0;
    for (let i = 0; i < buf.length; i++) {
        const v = (buf[i] - 128) / 128;
        sum += v * v;
    }
    return Math.sqrt(sum / buf.length);
}

// ---------------------------------------------------------------------------
// Microphone
// ---------------------------------------------------------------------------

async function startMic() {
    try {
        localStream = await navigator.mediaDevices.getUserMedia({
            audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true },
        });
        localAnalyser = makeAnalyser(localStream);
        applyMic(); // state may have arrived before the mic was ready
        log("microphone ready: " + (localStream.getAudioTracks()[0]?.label || "unknown"));
    } catch (e) {
        micError = "Mic blocked - enable it in the HappinessMP launcher: Options > WebUI > Allow Microphone";
        log("microphone error: " + e.name + ": " + e.message);
    }
}

// From Lua (keys): muted, push-to-talk mode, and whether the mic should send audio now
function setMicState(isMuted, isPushToTalk, isTransmitting) {
    muted = !!isMuted;
    pushToTalk = !!isPushToTalk;
    transmitting = !!isTransmitting;
    applyMic();
}

function applyMic() {
    if (localStream) localStream.getAudioTracks().forEach((t) => (t.enabled = transmitting));
}

// Private call: everyone except the call partner gets silence from us
function applyPrivacy() {
    const track = localStream ? localStream.getAudioTracks()[0] : null;
    peers.forEach((peer) => {
        if (!peer.sender) return;
        const allowed = !(privateCall && callPartner !== null) || peer.id === callPartner;
        const want = allowed ? track : null;
        if (peer.sender.track !== want) peer.sender.replaceTrack(want).catch(() => {});
    });
}

// ---------------------------------------------------------------------------
// Peers
// ---------------------------------------------------------------------------

function createPeer(id, initiator) {
    const pc = new RTCPeerConnection({ iceServers });
    const peer = { id, pc, audio: null, analyser: null, name: "", volume: 0, pendingIce: [], hasRemote: false };
    peers.set(id, peer);

    if (localStream) {
        const track = localStream.getAudioTracks()[0];
        peer.sender = pc.addTrack(track, localStream);
        // joining someone while we're in a private call: they get silence
        if (privateCall && callPartner !== null && id !== callPartner) peer.sender.replaceTrack(null).catch(() => {});
    } else {
        pc.addTransceiver("audio", { direction: "recvonly" }); // no mic: listen only
    }

    pc.onicecandidate = (e) => {
        if (e.candidate) sendSignal(id, { type: "ice", candidate: e.candidate });
    };

    pc.ontrack = (e) => {
        const stream = e.streams[0] || new MediaStream([e.track]);
        if (!peer.audio) {
            peer.audio = new Audio();
            peer.audio.autoplay = true;
            document.body.appendChild(peer.audio);
        }
        peer.audio.srcObject = stream;
        peer.audio.volume = peer.volume;
        peer.audio.play().catch((err) => log("audio play blocked: " + err.message));
        peer.analyser = makeAnalyser(stream);
    };

    pc.onconnectionstatechange = () => {
        if (pc.connectionState === "failed") {
            log("connection to " + id + " failed");
            failedAt.set(id, Date.now());
            closePeer(id);
        }
    };

    if (initiator) {
        pc.createOffer()
            .then((offer) => pc.setLocalDescription(offer))
            .then(() => sendSignal(id, { type: "offer", sdp: pc.localDescription }))
            .catch((e) => log("offer error: " + e.message));
    }
    return peer;
}

function closePeer(id) {
    const peer = peers.get(id);
    if (!peer) return;
    try { peer.pc.close(); } catch (e) {}
    if (peer.audio) {
        peer.audio.srcObject = null;
        peer.audio.remove();
    }
    peers.delete(id);
}

async function flushIce(peer) {
    for (const c of peer.pendingIce) {
        try { await peer.pc.addIceCandidate(c); } catch (e) {}
    }
    peer.pendingIce = [];
}

async function onSignal(from, json) {
    let msg;
    try { msg = JSON.parse(json); } catch (e) { return; }

    try {
        if (msg.type === "offer") {
            if (peers.has(from)) closePeer(from); // they restarted: start fresh
            const peer = createPeer(from, false);
            await peer.pc.setRemoteDescription(msg.sdp);
            peer.hasRemote = true;
            await flushIce(peer);
            const answer = await peer.pc.createAnswer();
            await peer.pc.setLocalDescription(answer);
            sendSignal(from, { type: "answer", sdp: peer.pc.localDescription });
        } else if (msg.type === "answer") {
            const peer = peers.get(from);
            if (!peer || peer.hasRemote) return;
            await peer.pc.setRemoteDescription(msg.sdp);
            peer.hasRemote = true;
            await flushIce(peer);
        } else if (msg.type === "ice") {
            const peer = peers.get(from);
            if (!peer) return;
            if (peer.hasRemote) await peer.pc.addIceCandidate(msg.candidate);
            else peer.pendingIce.push(msg.candidate);
        }
    } catch (e) {
        log("signal error (" + msg.type + " from " + from + "): " + e.message);
    }
}

// Lua: list of nearby players
function onPeers(list) {
    const seen = new Set();
    const now = Date.now();

    list.forEach((p) => {
        seen.add(p.id);
        const peer = peers.get(p.id);

        // volume: 1 right next to them, 0 at the edge of THEIR voice range (phone call = always 1)
        const volume = p.call ? 1 : (p.distance >= p.range ? 0 : Math.pow(1 - p.distance / p.range, 1.5));

        if (peer) {
            peer.name = p.name;
            peer.volume = volume;
            if (peer.audio) peer.audio.volume = Math.min(1, Math.max(0, volume));
            if (!p.call && p.distance > maxRange + DISCONNECT_MARGIN) closePeer(p.id);
        } else if ((p.call || p.distance <= maxRange + CONNECT_MARGIN) && myId !== null && myId < p.id) {
            // we have the lower id: we start the connection
            if (now - (failedAt.get(p.id) || 0) > RETRY_AFTER_MS) {
                const np = createPeer(p.id, true);
                np.name = p.name;
                np.volume = volume;
            }
        }
    });

    // players who left or switched session
    [...peers.keys()].forEach((id) => { if (!seen.has(id)) closePeer(id); });
}

// ---------------------------------------------------------------------------
// HUD
// ---------------------------------------------------------------------------

function renderHud() {
    const mic = $("mic");
    const talking = transmitting && localStream && level(localAnalyser) > TALK_THRESHOLD;

    mic.classList.toggle("error", !!micError);
    mic.classList.toggle("muted", muted && !micError);
    mic.classList.toggle("on", !!talking);
    $("micText").textContent = micError ? micError
        : muted ? `Muted (M) - ${rangeName}`
        : callPartner !== null && privateCall ? "In call (private) - hold N so people nearby hear you"
        : callPartner !== null ? `In call + nearby ${Math.round(rangeDist)}m`
        : pushToTalk && !transmitting ? `Hold N to talk - ${rangeName} ${Math.round(rangeDist)}m`
        : `${rangeName} ${Math.round(rangeDist)}m (F11)`;

    const speakers = $("speakers");
    speakers.innerHTML = "";
    peers.forEach((peer) => {
        if (peer.volume > 0 && level(peer.analyser) > TALK_THRESHOLD) {
            const el = document.createElement("div");
            el.className = "speaker";
            el.textContent = peer.name || `Player ${peer.id}`;
            speakers.appendChild(el);
        }
    });
}

// ---------------------------------------------------------------------------
// Events from Lua
// ---------------------------------------------------------------------------

if (inGame) {
    Events.Subscribe("init", async (json) => {
        const cfg = JSON.parse(json);
        myId = cfg.myId;
        iceServers = Array.isArray(cfg.iceServers) ? cfg.iceServers : Object.values(cfg.iceServers || {});
        maxRange = cfg.maxRange || 25;
        $("voice").classList.toggle("hidden", cfg.showHud === false);
        await startMic();
        setInterval(renderHud, 100);
        log("voice started, my id " + myId);
    });

    Events.Subscribe("peers", (json) => {
        try {
            const list = JSON.parse(json);
            onPeers(Array.isArray(list) ? list : Object.values(list || {}));
        } catch (e) { log("peers error: " + e.message); }
    });

    Events.Subscribe("signal", (from, json) => onSignal(from, json));

    Events.Subscribe("range", (name, dist) => { rangeName = name; rangeDist = dist; });

    Events.Subscribe("callPartner", (id, isPrivate) => {
        callPartner = id >= 0 ? id : null;
        privateCall = !!isPrivate;
        applyPrivacy();
        log(callPartner !== null ? `in call with ${callPartner}${privateCall ? " (private)" : ""}` : "call ended");
    });

    Events.Subscribe("micState", (isMuted, isPushToTalk, isTransmitting) =>
        setMicState(isMuted, isPushToTalk, isTransmitting));
}
