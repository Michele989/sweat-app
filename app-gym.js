// ================= PALESTRE PARTNER (Greengym e altre) =================
// - Registrazione con codice palestra (campo "authGymCode" nel form)
// - "La mia palestra": tessera con abbonamento + QR per entrare, countdown premio
// - Dashboard per i gestori della palestra (iscritti, abbonamenti, ingressi)
// - Sezione nel Pannello Admin per modificare palestre, gestori e premi
// Tutta la logica sensibile (estrazione, verifica ingresso, permessi) sta nel
// database (schema-v13.sql): qui c'è solo l'interfaccia.

let myGymMemberships = [];   // [{ ...membership, gyms: {...gym} }]
let myStaffGyms = [];        // palestre che posso gestire (gestore o admin)
let gymDashCurrentId = null; // palestra aperta nella dashboard
let gymMembersCache = [];
let gymServerOffsetMs = 0;   // differenza tra orologio del server e del telefono
let gymTickTimer = null;
let gymScanStream = null;
let gymScanActive = false;

function gymEl(tag, cls, text){
  const e = document.createElement(tag);
  if(cls) e.className = cls;
  if(text !== undefined && text !== null) e.textContent = text;
  return e;
}

function gymLogoUrl(gym){
  return (gym && gym.logo_url) ? gym.logo_url : "assets/icon-192.png";
}

function gymPad(n){ return n < 10 ? "0" + n : "" + n; }

function gymToday(){
  const d = new Date();
  return d.getFullYear() + "-" + gymPad(d.getMonth() + 1) + "-" + gymPad(d.getDate());
}

function gymAddMonths(dateStr, months){
  const p = dateStr.split("-").map(Number);
  const d = new Date(p[0], p[1] - 1 + months, p[2]);
  return d.getFullYear() + "-" + gymPad(d.getMonth() + 1) + "-" + gymPad(d.getDate());
}

function gymFormatDate(dateStr){
  if(!dateStr) return "—";
  const p = dateStr.split("-");
  return p[2] + "/" + p[1] + "/" + p[0];
}

function gymDaysLeft(endStr){
  if(!endStr) return null;
  const a = gymToday().split("-").map(Number);
  const b = endStr.split("-").map(Number);
  const da = Date.UTC(a[0], a[1] - 1, a[2]);
  const db = Date.UTC(b[0], b[1] - 1, b[2]);
  return Math.round((db - da) / 86400000);
}

// Stesso calcolo del database (gym_effective_status): attivo ma scaduto -> scaduto
function gymEffectiveStatus(status, endStr){
  if(status === "attivo" && endStr && gymDaysLeft(endStr) < 0) return "scaduto";
  return status;
}

const GYM_STATUS_LABEL = { attivo: "Attivo", in_attesa: "In attesa di attivazione", scaduto: "Scaduto", sospeso: "Sospeso" };

function gymStatusPill(status){
  const pill = gymEl("span", "gym-pill gym-pill-" + status, GYM_STATUS_LABEL[status] || status);
  return pill;
}

// ---------------------------------------------------------------
// Caricamento ruoli: iscrizioni e palestre gestite
// ---------------------------------------------------------------
async function initGymFeatures(){
  if(!supabaseClient || !currentUser) return;
  try {
    const { data: mem } = await supabaseClient.from("gym_memberships").select("*, gyms(*)").eq("user_id", currentUser.id);
    myGymMemberships = (mem || []).filter(function(m){ return m.gyms; });
  } catch(e){ myGymMemberships = []; }

  try {
    if(currentProfile && currentProfile.is_admin){
      const { data } = await supabaseClient.from("gyms").select("*").order("created_at");
      myStaffGyms = data || [];
    } else {
      const { data } = await supabaseClient.from("gym_staff").select("gyms(*)").eq("user_id", currentUser.id);
      myStaffGyms = (data || []).map(function(r){ return r.gyms; }).filter(Boolean);
    }
  } catch(e){ myStaffGyms = []; }

  const dashBtn = document.getElementById("gymDashBtn");
  if(dashBtn) dashBtn.style.display = myStaffGyms.length ? "block" : "none";
  const gymBtn = document.getElementById("gymProfileBtn");
  if(gymBtn){
    gymBtn.textContent = myGymMemberships.length ? ("🏋️ " + myGymMemberships[0].gyms.name) : "🏷️ Ho un codice palestra";
  }
  if(document.getElementById("screen-feed") && document.getElementById("screen-feed").classList.contains("active")){
    loadFeedGymCard();
  }
}

// ---------------------------------------------------------------
// Registrazione: campo codice palestra
// ---------------------------------------------------------------
let gymCodeCheckTimer = null;
let gymCodeLastValid = null; // null = non verificato, true/false = esito

function onGymCodeInput(){
  const input = document.getElementById("authGymCode");
  const status = document.getElementById("authGymStatus");
  if(!input || !status) return;
  clearTimeout(gymCodeCheckTimer);
  const code = input.value.trim();
  gymCodeLastValid = null;
  status.innerHTML = "";
  if(!code) return;
  gymCodeCheckTimer = setTimeout(async function(){
    const res = await checkGymCode(code);
    if(input.value.trim() !== code) return; // nel frattempo è cambiato
    gymCodeLastValid = !!res;
    status.innerHTML = "";
    if(res){
      const img = gymEl("img", "gym-auth-logo");
      img.src = gymLogoUrl(res); img.alt = "Logo " + res.name;
      status.appendChild(img);
      status.appendChild(gymEl("span", "gym-auth-ok", "Codice valido: " + res.name));
    } else {
      status.appendChild(gymEl("span", "gym-auth-bad", "Codice non valido"));
    }
  }, 400);
}

async function checkGymCode(code){
  if(!supabaseClient) return null;
  try {
    const { data, error } = await supabaseClient.rpc("check_gym_code", { p_code: code });
    if(error) return null;
    return (data && data.length) ? data[0] : null;
  } catch(e){ return null; }
}

// Chiamata da handleAuthSubmit prima di registrare: se l'utente ha scritto un
// codice sbagliato lo avvisiamo invece di iscriverlo "a vuoto" senza dirglielo.
async function validateGymCodeForSignup(code){
  const res = await checkGymCode(code);
  return !!res;
}

// ---------------------------------------------------------------
// "La mia palestra": tessera + QR + countdown
// ---------------------------------------------------------------
function renderQr(container, text){
  container.innerHTML = "";
  if(typeof qrcode !== "function"){
    container.appendChild(gymEl("div", "gym-qr-fallback", text));
    return;
  }
  const qr = qrcode(0, "M");
  qr.addData(text);
  qr.make();
  const n = qr.getModuleCount();
  const quiet = 3;
  const size = n + quiet * 2;
  let path = "";
  for(let r = 0; r < n; r++){
    for(let c = 0; c < n; c++){
      if(qr.isDark(r, c)) path += "M" + (c + quiet) + " " + (r + quiet) + "h1v1h-1z";
    }
  }
  const ns = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(ns, "svg");
  svg.setAttribute("viewBox", "0 0 " + size + " " + size);
  svg.setAttribute("shape-rendering", "crispEdges");
  svg.setAttribute("role", "img");
  svg.setAttribute("aria-label", "QR code della tessera " + text);
  const bg = document.createElementNS(ns, "rect");
  bg.setAttribute("width", size); bg.setAttribute("height", size); bg.setAttribute("fill", "#ffffff");
  const p = document.createElementNS(ns, "path");
  p.setAttribute("d", path); p.setAttribute("fill", "#000000");
  svg.appendChild(bg); svg.appendChild(p);
  container.appendChild(svg);
}

async function loadMyGymScreen(){
  const body = document.getElementById("gymScreenBody");
  if(!body) return;
  body.innerHTML = "";
  body.appendChild(gymEl("div", "live-row", "Caricamento…"));
  await initGymFeatures();
  body.innerHTML = "";

  myGymMemberships.forEach(function(m){ body.appendChild(buildGymCard(m)); });
  if(!myGymMemberships.length){
    const empty = gymEl("div", "gym-empty");
    empty.appendChild(gymEl("div", "gym-empty-title", "Non sei ancora iscritto a nessuna palestra"));
    empty.appendChild(gymEl("p", "gym-empty-sub", "Se la tua palestra collabora con Sweat, inserisci qui il codice che ti ha dato per vedere abbonamento e QR di ingresso."));
    body.appendChild(empty);
  }
  body.appendChild(buildJoinGymBox());
  startGymTick();
}

function buildGymCard(m){
  const gym = m.gyms;
  const wrap = gymEl("div", "gym-card-wrap");

  const head = gymEl("div", "gym-head");
  const logo = gymEl("img", "gym-logo");
  logo.src = gymLogoUrl(gym); logo.alt = "Logo " + gym.name;
  head.appendChild(logo);
  const ht = gymEl("div", "gym-head-text");
  ht.appendChild(gymEl("div", "gym-name", gym.name));
  if(gym.description) ht.appendChild(gymEl("div", "gym-desc", gym.description));
  head.appendChild(ht);
  wrap.appendChild(head);

  const state = gymEffectiveStatus(m.status, m.end_date);
  const card = gymEl("div", "gym-member-card gym-state-" + state);

  const top = gymEl("div", "gym-card-top");
  top.appendChild(gymEl("div", "gym-plan", m.plan_name || "Abbonamento"));
  top.appendChild(gymStatusPill(state));
  card.appendChild(top);

  const dates = gymEl("div", "gym-dates");
  const d1 = gymEl("div", "gym-date-box"); d1.appendChild(gymEl("span", null, "Dal")); d1.appendChild(gymEl("b", null, gymFormatDate(m.start_date)));
  const d2 = gymEl("div", "gym-date-box"); d2.appendChild(gymEl("span", null, "Valido fino al")); d2.appendChild(gymEl("b", null, gymFormatDate(m.end_date)));
  dates.appendChild(d1); dates.appendChild(d2);
  card.appendChild(dates);

  if(state === "attivo" && m.end_date){
    const left = gymDaysLeft(m.end_date);
    const msg = left === 0 ? "Scade oggi" : (left === 1 ? "Scade domani" : "Mancano " + left + " giorni");
    card.appendChild(gymEl("div", "gym-daysleft" + (left <= 7 ? " warn" : ""), msg));
  } else if(state === "in_attesa"){
    card.appendChild(gymEl("div", "gym-daysleft", "La palestra attiverà il tuo abbonamento: appena fatto lo vedrai qui."));
  } else if(state === "scaduto"){
    card.appendChild(gymEl("div", "gym-daysleft warn", "Rinnova in palestra per continuare ad entrare."));
  }

  const qrBox = gymEl("div", "gym-qr-box");
  const qrInner = gymEl("div", "gym-qr");
  renderQr(qrInner, m.member_code);
  qrBox.appendChild(qrInner);
  qrBox.appendChild(gymEl("div", "gym-qr-code", m.member_code));
  qrBox.appendChild(gymEl("div", "gym-qr-hint", "Mostra questo QR all'ingresso della palestra"));
  card.appendChild(qrBox);
  wrap.appendChild(card);

  const prizeBox = gymEl("div", "gym-prize-box");
  prizeBox.setAttribute("data-gym-id", gym.id);
  wrap.appendChild(prizeBox);
  loadGymPrizeInto(prizeBox, gym, false);

  const leave = gymEl("button", "gym-leave-btn", "Esci da " + gym.name);
  leave.onclick = function(){ leaveGym(m); };
  wrap.appendChild(leave);
  return wrap;
}

function buildJoinGymBox(){
  const box = gymEl("div", "filter-card gym-join-box");
  box.appendChild(gymEl("span", "field-label", "Hai un codice palestra?"));
  const row = gymEl("div", "gym-join-row");
  const input = gymEl("input");
  input.type = "text"; input.id = "gymJoinInput"; input.placeholder = "Es. GREENGYM";
  input.autocapitalize = "characters"; input.autocomplete = "off";
  const btn = gymEl("button", "primary-btn", "Aggiungi");
  btn.style.width = "auto"; btn.style.padding = "12px 18px";
  btn.onclick = joinGymFromScreen;
  row.appendChild(input); row.appendChild(btn);
  box.appendChild(row);
  return box;
}

async function joinGymFromScreen(){
  const input = document.getElementById("gymJoinInput");
  const code = input ? input.value.trim() : "";
  if(!code){ toast("Inserisci il codice"); return; }
  try {
    const { error } = await supabaseClient.rpc("join_gym_with_code", { p_code: code });
    if(error) throw error;
    toast("Palestra aggiunta!");
    await loadMyGymScreen();
  } catch(e){
    toast((e && e.message) ? e.message : "Codice non valido");
  }
}

async function leaveGym(m){
  if(!window.confirm("Vuoi uscire da " + m.gyms.name + "? Perderai la tessera e non parteciperai più al premio.")) return;
  try {
    const { error } = await supabaseClient.from("gym_memberships").delete().eq("id", m.id);
    if(error) throw error;
    toast("Sei uscito dalla palestra");
    await loadMyGymScreen();
  } catch(e){ toast("Operazione non riuscita, riprova"); }
}

// ---------------------------------------------------------------
// Countdown + premio
// ---------------------------------------------------------------
async function fetchGymPrize(gymId){
  try {
    const { data, error } = await supabaseClient.rpc("get_gym_prize", { p_gym: gymId });
    if(error || !data) return null;
    gymServerOffsetMs = Date.parse(data.now) - Date.now();
    return data;
  } catch(e){ return null; }
}

function gymFormatRemaining(ms){
  if(ms < 0) ms = 0;
  const s = Math.floor(ms / 1000);
  return {
    d: Math.floor(s / 86400),
    h: Math.floor((s % 86400) / 3600),
    m: Math.floor((s % 3600) / 60),
    s: s % 60
  };
}

function buildCountdownBlock(endsAtIso){
  const cd = gymEl("div", "gym-countdown");
  cd.setAttribute("data-ends", endsAtIso);
  ["Giorni", "Ore", "Minuti", "Secondi"].forEach(function(label){
    const cell = gymEl("div", "gym-cd-cell");
    cell.appendChild(gymEl("b", null, "--"));
    cell.appendChild(gymEl("span", null, label));
    cd.appendChild(cell);
  });
  return cd;
}

async function loadGymPrizeInto(box, gym, compact){
  const prize = await fetchGymPrize(gym.id);
  box.innerHTML = "";
  if(!prize) return;

  const inner = gymEl("div", "gym-prize" + (compact ? " compact" : ""));
  inner.appendChild(gymEl("div", "gym-prize-label", "🎁 " + prize.title));
  if(prize.description && !compact) inner.appendChild(gymEl("p", "gym-prize-desc", prize.description));

  if(prize.drawn){
    if(prize.i_am_winner){
      inner.appendChild(gymEl("div", "gym-winner me", "🎉 Hai vinto il premio! Presentati in palestra per ritirarlo."));
    } else {
      inner.appendChild(gymEl("div", "gym-winner", "Premio assegnato a " + (prize.winner_name || "un iscritto")));
    }
  } else if(Date.parse(prize.ends_at) <= Date.now() + gymServerOffsetMs){
    // Tempo scaduto ma nessun vincitore (es. ancora nessun iscritto idoneo):
    // niente countdown, altrimenti continuerebbe a richiedere l'estrazione.
    inner.appendChild(gymEl("div", "gym-winner", "Countdown concluso: l'estrazione avviene appena c'è almeno un iscritto idoneo."));
  } else {
    const cd = buildCountdownBlock(prize.ends_at);
    cd.setAttribute("data-gym-id", gym.id);
    inner.appendChild(cd);
    inner.appendChild(gymEl("div", "gym-prize-meta", "Estrazione automatica tra tutti gli iscritti · " + prize.participants + (prize.participants === 1 ? " partecipante" : " partecipanti")));
    updateGymCountdowns();
  }
  box.appendChild(inner);
}

function startGymTick(){
  if(gymTickTimer) return;
  gymTickTimer = setInterval(updateGymCountdowns, 1000);
}

function updateGymCountdowns(){
  const list = document.querySelectorAll(".gym-countdown[data-ends]");
  if(!list.length){
    if(gymTickTimer){ clearInterval(gymTickTimer); gymTickTimer = null; }
    return;
  }
  const now = Date.now() + gymServerOffsetMs;
  list.forEach(function(cd){
    const left = Date.parse(cd.getAttribute("data-ends")) - now;
    const t = gymFormatRemaining(left);
    const vals = [t.d, gymPad(t.h), gymPad(t.m), gymPad(t.s)];
    const cells = cd.querySelectorAll(".gym-cd-cell b");
    for(let i = 0; i < cells.length; i++) cells[i].textContent = vals[i];
    if(left <= 0 && !cd.getAttribute("data-fired")){
      cd.setAttribute("data-fired", "1");
      // Tempo scaduto: chiediamo al server lo stato, che fa partire l'estrazione.
      const gid = cd.getAttribute("data-gym-id");
      const box = cd.closest(".gym-prize-box") || cd.closest(".gym-feed-card") || cd.parentElement;
      setTimeout(function(){
        const gym = { id: gid };
        if(box && box.classList && box.classList.contains("gym-prize-box")) loadGymPrizeInto(box, gym, false);
        else { loadFeedGymCard(); if(document.getElementById("screen-gymdash").classList.contains("active")) loadGymDashboard(); }
      }, 1500);
    }
  });
  if(typeof startGymTick === "function") startGymTick();
}

// Card compatta in cima al feed per chi è iscritto a una palestra con premio
async function loadFeedGymCard(){
  const slot = document.getElementById("feedGymCard");
  if(!slot || !supabaseClient || !currentUser) return;
  if(!myGymMemberships.length){ slot.innerHTML = ""; return; }
  const gym = myGymMemberships[0].gyms;
  const prize = await fetchGymPrize(gym.id);
  slot.innerHTML = "";
  if(!prize) return;

  const card = gymEl("div", "gym-feed-card");
  card.onclick = function(){ go("palestra"); };
  card.setAttribute("data-gym-id", gym.id);
  const logo = gymEl("img", "gym-feed-logo");
  logo.src = gymLogoUrl(gym); logo.alt = "Logo " + gym.name;
  card.appendChild(logo);
  const txt = gymEl("div", "gym-feed-text");
  txt.appendChild(gymEl("div", "gym-feed-title", gym.name + " · " + prize.title));
  if(prize.drawn){
    txt.appendChild(gymEl("div", "gym-feed-sub", prize.i_am_winner ? "🎉 Hai vinto! Tocca per i dettagli" : "Premio assegnato a " + (prize.winner_name || "un iscritto")));
  } else if(Date.parse(prize.ends_at) <= Date.now() + gymServerOffsetMs){
    txt.appendChild(gymEl("div", "gym-feed-sub", "Countdown concluso · estrazione in arrivo"));
  } else {
    const cd = buildCountdownBlock(prize.ends_at);
    cd.classList.add("mini");
    cd.setAttribute("data-gym-id", gym.id);
    txt.appendChild(cd);
  }
  card.appendChild(txt);
  slot.appendChild(card);
  updateGymCountdowns();
}

// ---------------------------------------------------------------
// Dashboard del gestore
// ---------------------------------------------------------------
async function loadGymDashboard(){
  const body = document.getElementById("gymDashBody");
  if(!body) return;
  if(!myStaffGyms.length) await initGymFeatures();
  if(!myStaffGyms.length){
    body.innerHTML = "";
    body.appendChild(gymEl("div", "live-row", "Non gestisci nessuna palestra"));
    return;
  }
  if(!gymDashCurrentId || !myStaffGyms.some(function(g){ return g.id === gymDashCurrentId; })){
    gymDashCurrentId = myStaffGyms[0].id;
  }
  const gym = myStaffGyms.find(function(g){ return g.id === gymDashCurrentId; });
  body.innerHTML = "";

  if(myStaffGyms.length > 1){
    const sel = gymEl("select", "gym-select");
    myStaffGyms.forEach(function(g){
      const o = gymEl("option", null, g.name); o.value = g.id;
      if(g.id === gymDashCurrentId) o.selected = true;
      sel.appendChild(o);
    });
    sel.onchange = function(){ gymDashCurrentId = sel.value; loadGymDashboard(); };
    body.appendChild(sel);
  }

  const head = gymEl("div", "gym-head");
  const logo = gymEl("img", "gym-logo");
  logo.src = gymLogoUrl(gym); logo.alt = "Logo " + gym.name;
  head.appendChild(logo);
  const ht = gymEl("div", "gym-head-text");
  ht.appendChild(gymEl("div", "gym-name", gym.name));
  ht.appendChild(gymEl("div", "gym-desc", "Codice iscrizione: " + gym.code));
  head.appendChild(ht);
  body.appendChild(head);

  const statsWrap = gymEl("div", "gym-stats");
  statsWrap.id = "gymStatsGrid";
  body.appendChild(statsWrap);

  const prizeBox = gymEl("div", "gym-prize-box");
  body.appendChild(prizeBox);

  // Verifica tessera
  const verify = gymEl("div", "filter-card");
  verify.appendChild(gymEl("span", "field-label", "Verifica tessera all'ingresso"));
  const vrow = gymEl("div", "gym-join-row");
  const vin = gymEl("input"); vin.type = "text"; vin.id = "gymVerifyInput"; vin.placeholder = "Codice sotto al QR (es. SW1A2B3C4D5E)";
  vin.autocapitalize = "characters"; vin.autocomplete = "off";
  const vbtn = gymEl("button", "primary-btn", "Verifica");
  vbtn.style.width = "auto"; vbtn.style.padding = "12px 18px";
  vbtn.onclick = function(){ gymVerifyCode(vin.value); };
  vin.onkeydown = function(e){ if(e.key === "Enter") gymVerifyCode(vin.value); };
  vrow.appendChild(vin); vrow.appendChild(vbtn);
  verify.appendChild(vrow);
  if("BarcodeDetector" in window && navigator.mediaDevices && navigator.mediaDevices.getUserMedia){
    const scan = gymEl("button", "gym-scan-btn", "📷 Scansiona il QR con la fotocamera");
    scan.onclick = startGymScan;
    verify.appendChild(scan);
  }
  const result = gymEl("div", "gym-verify-result"); result.id = "gymVerifyResult";
  verify.appendChild(result);
  body.appendChild(verify);

  // Iscritti
  body.appendChild(gymEl("div", "section-label", "Iscritti"));
  const search = gymEl("input", "gym-search");
  search.type = "search"; search.placeholder = "Cerca per nome o codice tessera"; search.id = "gymMemberSearch";
  search.oninput = function(){ renderGymMembers(); };
  body.appendChild(search);
  const list = gymEl("div", "gym-members"); list.id = "gymMembersList";
  list.appendChild(gymEl("div", "live-row", "Caricamento…"));
  body.appendChild(list);

  loadGymStats();
  loadGymPrizeInto(prizeBox, gym, false);
  loadGymMembers();
  startGymTick();
}

async function loadGymStats(){
  const grid = document.getElementById("gymStatsGrid");
  if(!grid || !gymDashCurrentId) return;
  try {
    const { data, error } = await supabaseClient.rpc("gym_dashboard_stats", { p_gym: gymDashCurrentId });
    if(error) throw error;
    const items = [
      ["totale", "iscritti"], ["attivi", "attivi"], ["in_scadenza", "in scadenza (7gg)"],
      ["scaduti", "scaduti"], ["in_attesa", "da attivare"], ["nuovi_7g", "nuovi (7gg)"],
      ["checkin_oggi", "ingressi oggi"], ["checkin_7g", "ingressi (7gg)"]
    ];
    grid.innerHTML = "";
    items.forEach(function(it){
      const box = gymEl("div", "stat-box");
      box.appendChild(gymEl("b", null, String(data[it[0]] || 0)));
      box.appendChild(gymEl("span", null, it[1]));
      grid.appendChild(box);
    });
  } catch(e){
    grid.innerHTML = "";
    grid.appendChild(gymEl("div", "live-row", "Statistiche non disponibili"));
  }
}

async function loadGymMembers(){
  const gid = gymDashCurrentId;
  try {
    const { data: mem, error } = await supabaseClient.from("gym_memberships").select("*").eq("gym_id", gid).order("joined_at", { ascending: false });
    if(error) throw error;
    const ids = (mem || []).map(function(m){ return m.user_id; });
    const profiles = {};
    for(let i = 0; i < ids.length; i += 80){
      const chunk = ids.slice(i, i + 80);
      const { data: ps } = await supabaseClient.from("profiles").select("id,name,avatar_url").in("id", chunk);
      (ps || []).forEach(function(p){ profiles[p.id] = p; });
    }
    gymMembersCache = (mem || []).map(function(m){ return Object.assign({}, m, { profile: profiles[m.user_id] || {} }); });
  } catch(e){ gymMembersCache = []; }
  renderGymMembers();
}

function renderGymMembers(){
  const list = document.getElementById("gymMembersList");
  if(!list) return;
  const q = ((document.getElementById("gymMemberSearch") || {}).value || "").trim().toLowerCase();
  const rows = gymMembersCache.filter(function(m){
    if(!q) return true;
    return (m.profile.name || "").toLowerCase().indexOf(q) !== -1 || (m.member_code || "").toLowerCase().indexOf(q) !== -1;
  });
  list.innerHTML = "";
  if(!rows.length){
    list.appendChild(gymEl("div", "live-row", q ? "Nessun risultato" : "Ancora nessun iscritto: condividi il codice della palestra!"));
    return;
  }
  rows.forEach(function(m){ list.appendChild(buildMemberRow(m)); });
}

function buildMemberRow(m){
  const state = gymEffectiveStatus(m.status, m.end_date);
  const row = gymEl("div", "gym-member-row");
  const head = gymEl("div", "gym-member-head");
  const av = gymEl("div", "avatar a1");
  av.style.width = "36px"; av.style.height = "36px"; av.style.fontSize = "13px";
  setAvatarContent(av, m.profile.name || "?", m.profile.avatar_url);
  head.appendChild(av);
  const info = gymEl("div", "gym-member-info");
  info.appendChild(gymEl("div", "gym-member-name", m.profile.name || "Iscritto"));
  info.appendChild(gymEl("div", "gym-member-sub", (m.plan_name || "Nessun piano") + " · fino al " + gymFormatDate(m.end_date)));
  head.appendChild(info);
  head.appendChild(gymStatusPill(state));
  row.appendChild(head);

  const editor = gymEl("div", "gym-member-editor");
  editor.style.display = "none";
  head.onclick = function(){
    editor.style.display = editor.style.display === "none" ? "block" : "none";
  };

  editor.appendChild(gymEl("div", "gym-member-code", "Tessera " + m.member_code));

  const quick = gymEl("div", "gym-quick");
  [[1, "+1 mese"], [3, "+3 mesi"], [6, "+6 mesi"], [12, "+12 mesi"]].forEach(function(q){
    const b = gymEl("button", "gym-quick-btn", q[1]);
    b.onclick = function(){ gymActivate(m, q[0]); };
    quick.appendChild(b);
  });
  editor.appendChild(quick);

  const planIn = gymEl("input"); planIn.type = "text"; planIn.placeholder = "Nome piano (es. Mensile)"; planIn.value = m.plan_name || "";
  const startIn = gymEl("input"); startIn.type = "date"; startIn.value = m.start_date || "";
  const endIn = gymEl("input"); endIn.type = "date"; endIn.value = m.end_date || "";
  const statusSel = gymEl("select");
  Object.keys(GYM_STATUS_LABEL).forEach(function(k){
    const o = gymEl("option", null, GYM_STATUS_LABEL[k]); o.value = k;
    if(k === m.status) o.selected = true;
    statusSel.appendChild(o);
  });
  [["Piano", planIn], ["Inizio", startIn], ["Scadenza", endIn], ["Stato", statusSel]].forEach(function(p){
    const fr = gymEl("div", "field-row");
    fr.appendChild(gymEl("span", "field-label", p[0]));
    fr.appendChild(p[1]);
    editor.appendChild(fr);
  });
  const save = gymEl("button", "primary-btn", "Salva abbonamento");
  save.style.padding = "12px";
  save.onclick = function(){
    gymSaveMembership(m, {
      plan_name: planIn.value.trim() || null,
      start_date: startIn.value || null,
      end_date: endIn.value || null,
      status: statusSel.value
    });
  };
  editor.appendChild(save);
  row.appendChild(editor);
  return row;
}

async function gymSaveMembership(m, patch){
  try {
    const { error } = await supabaseClient.from("gym_memberships").update(patch).eq("id", m.id);
    if(error) throw error;
    toast("Abbonamento aggiornato");
    await loadGymMembers();
    loadGymStats();
  } catch(e){ toast("Salvataggio non riuscito"); }
}

// Attiva/rinnova: se l'abbonamento è ancora valido si allunga dalla scadenza,
// altrimenti riparte da oggi.
async function gymActivate(m, months){
  const today = gymToday();
  const stillValid = m.end_date && gymDaysLeft(m.end_date) >= 0 && m.status === "attivo";
  const start = stillValid ? (m.start_date || today) : today;
  const base = stillValid ? m.end_date : today;
  const plan = m.plan_name || (months === 1 ? "Mensile" : months === 12 ? "Annuale" : months + " mesi");
  await gymSaveMembership(m, { plan_name: plan, status: "attivo", start_date: start, end_date: gymAddMonths(base, months) });
}

async function gymVerifyCode(raw){
  const code = (raw || "").trim();
  const out = document.getElementById("gymVerifyResult");
  if(!out) return;
  if(!code){ toast("Inserisci il codice tessera"); return; }
  out.innerHTML = "";
  try {
    const { data, error } = await supabaseClient.rpc("gym_checkin", { p_member_code: code });
    if(error) throw error;
    const box = gymEl("div", "gym-verify-box " + (data.ok ? "ok" : "ko"));
    if(data.ok){
      box.appendChild(gymEl("div", "gym-verify-title", "✅ Ingresso consentito"));
      box.appendChild(gymEl("div", "gym-verify-sub", (data.name || "Iscritto") + " · " + (data.plan || "Abbonamento") + " · fino al " + gymFormatDate(data.end_date)));
      const input = document.getElementById("gymVerifyInput"); if(input) input.value = "";
      loadGymStats();
    } else {
      const reasons = { non_trovata: "Tessera non trovata per questa palestra", in_attesa: "Abbonamento non ancora attivato", scaduto: "Abbonamento scaduto", sospeso: "Abbonamento sospeso" };
      box.appendChild(gymEl("div", "gym-verify-title", "⛔ Ingresso non consentito"));
      box.appendChild(gymEl("div", "gym-verify-sub", (reasons[data.reason] || "Tessera non valida") + (data.name ? " · " + data.name : "")));
    }
    out.appendChild(box);
  } catch(e){
    out.appendChild(gymEl("div", "gym-verify-box ko", "Verifica non riuscita, riprova"));
  }
}

// Scansione QR con la fotocamera (solo browser che supportano BarcodeDetector)
async function startGymScan(){
  if(gymScanActive) return;
  let overlay = document.getElementById("gymScanOverlay");
  if(!overlay){
    overlay = gymEl("div", "gym-scan-overlay"); overlay.id = "gymScanOverlay";
    const video = gymEl("video", "gym-scan-video"); video.setAttribute("playsinline", ""); video.muted = true; video.id = "gymScanVideo";
    const hint = gymEl("div", "gym-scan-hint", "Inquadra il QR della tessera");
    const close = gymEl("button", "gym-scan-close", "Chiudi"); close.onclick = stopGymScan;
    overlay.appendChild(video); overlay.appendChild(hint); overlay.appendChild(close);
    document.body.appendChild(overlay);
  }
  overlay.style.display = "flex";
  try {
    const stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: "environment" } });
    gymScanStream = stream; gymScanActive = true;
    const video = document.getElementById("gymScanVideo");
    video.srcObject = stream; await video.play();
    const detector = new BarcodeDetector({ formats: ["qr_code"] });
    const loop = async function(){
      if(!gymScanActive) return;
      try {
        const codes = await detector.detect(video);
        if(codes && codes.length){
          const value = codes[0].rawValue || "";
          if(/^SW[A-Z0-9]{6,}$/i.test(value)){
            stopGymScan();
            const input = document.getElementById("gymVerifyInput"); if(input) input.value = value;
            gymVerifyCode(value);
            return;
          }
        }
      } catch(e){}
      setTimeout(loop, 350);
    };
    loop();
  } catch(e){
    stopGymScan();
    toast("Non riesco ad usare la fotocamera: inserisci il codice a mano");
  }
}

function stopGymScan(){
  gymScanActive = false;
  if(gymScanStream){ gymScanStream.getTracks().forEach(function(t){ t.stop(); }); gymScanStream = null; }
  const overlay = document.getElementById("gymScanOverlay");
  if(overlay) overlay.style.display = "none";
}

// ---------------------------------------------------------------
// Pannello Admin: palestre, gestori, premi (visibile solo al creatore)
// ---------------------------------------------------------------
function gymToLocalInput(iso){
  if(!iso) return "";
  const d = new Date(iso);
  return d.getFullYear() + "-" + gymPad(d.getMonth() + 1) + "-" + gymPad(d.getDate()) + "T" + gymPad(d.getHours()) + ":" + gymPad(d.getMinutes());
}

async function loadAdminGyms(){
  const wrap = document.getElementById("adminGymsWrap");
  if(!wrap || !currentProfile || !currentProfile.is_admin) return;
  wrap.innerHTML = "";
  try {
    const { data: gyms, error } = await supabaseClient.from("gyms").select("*").order("created_at");
    if(error) throw error;
    const { data: prizes } = await supabaseClient.from("gym_prizes").select("*");
    const { data: counts } = await supabaseClient.from("gym_memberships").select("gym_id");
    const countBy = {};
    (counts || []).forEach(function(c){ countBy[c.gym_id] = (countBy[c.gym_id] || 0) + 1; });
    (gyms || []).forEach(function(g){
      const prize = (prizes || []).filter(function(p){ return p.gym_id === g.id; }).sort(function(a, b){ return Date.parse(b.ends_at) - Date.parse(a.ends_at); })[0] || null;
      wrap.appendChild(buildAdminGymCard(g, prize, countBy[g.id] || 0));
    });
    if(!gyms || !gyms.length) wrap.appendChild(gymEl("div", "live-row", "Nessuna palestra ancora"));
  } catch(e){
    wrap.appendChild(gymEl("div", "live-row", "Impossibile caricare le palestre (hai eseguito schema-v13.sql?)"));
  }
}

function adminField(label, input){
  const fr = gymEl("div", "field-row");
  fr.appendChild(gymEl("span", "field-label", label));
  fr.appendChild(input);
  return fr;
}

function buildAdminGymCard(g, prize, memberCount){
  const card = gymEl("div", "filter-card gym-admin-card");

  const head = gymEl("div", "gym-head");
  const logo = gymEl("img", "gym-logo small"); logo.src = gymLogoUrl(g); logo.alt = "Logo " + g.name;
  head.appendChild(logo);
  const ht = gymEl("div", "gym-head-text");
  ht.appendChild(gymEl("div", "gym-name", g.name));
  ht.appendChild(gymEl("div", "gym-desc", memberCount + " iscritti"));
  head.appendChild(ht);
  const open = gymEl("button", "gym-quick-btn", "Apri dashboard");
  open.onclick = function(){ gymDashCurrentId = g.id; initGymFeatures().then(function(){ go("gymdash"); }); };
  head.appendChild(open);
  card.appendChild(head);

  const nameIn = gymEl("input"); nameIn.type = "text"; nameIn.value = g.name;
  const codeIn = gymEl("input"); codeIn.type = "text"; codeIn.value = g.code; codeIn.autocapitalize = "characters";
  const descIn = gymEl("input"); descIn.type = "text"; descIn.value = g.description || "";
  const logoIn = gymEl("input"); logoIn.type = "text"; logoIn.value = g.logo_url || ""; logoIn.placeholder = "Link immagine, oppure carica un file qui sotto";
  const fileIn = gymEl("input"); fileIn.type = "file"; fileIn.accept = "image/*";
  fileIn.onchange = async function(){
    if(!fileIn.files || !fileIn.files[0]) return;
    try {
      const url = await uploadFileToBucket("gym-logos", fileIn.files[0]);
      logoIn.value = url; logo.src = url;
      toast("Logo caricato: premi Salva palestra");
    } catch(e){ toast("Caricamento logo non riuscito"); }
  };
  const activeSel = gymEl("select");
  [["true", "Attiva (il codice funziona)"], ["false", "Disattivata (il codice non funziona)"]].forEach(function(o){
    const op = gymEl("option", null, o[1]); op.value = o[0]; if(String(g.active !== false) === o[0]) op.selected = true; activeSel.appendChild(op);
  });
  card.appendChild(adminField("Nome palestra", nameIn));
  card.appendChild(adminField("Codice di registrazione", codeIn));
  card.appendChild(adminField("Descrizione breve", descIn));
  card.appendChild(adminField("Logo", logoIn));
  card.appendChild(adminField("Carica nuovo logo", fileIn));
  card.appendChild(adminField("Stato", activeSel));
  const saveBtn = gymEl("button", "primary-btn", "Salva palestra"); saveBtn.style.padding = "12px";
  saveBtn.onclick = async function(){
    try {
      const { error } = await supabaseClient.from("gyms").update({
        name: nameIn.value.trim() || g.name, code: codeIn.value.trim().toUpperCase() || g.code,
        description: descIn.value.trim() || null, logo_url: logoIn.value.trim() || null, active: activeSel.value === "true"
      }).eq("id", g.id);
      if(error) throw error;
      toast("Palestra salvata"); loadAdminGyms(); initGymFeatures();
    } catch(e){ toast(e && e.code === "23505" ? "Questo codice esiste già, scegline un altro" : "Salvataggio non riuscito"); }
  };
  card.appendChild(saveBtn);

  // Gestori
  card.appendChild(gymEl("div", "gym-admin-sub", "Gestori della pagina (vedono la dashboard)"));
  const staffList = gymEl("div", "gym-staff-list");
  card.appendChild(staffList);
  const addRow = gymEl("div", "gym-join-row");
  const emailIn = gymEl("input"); emailIn.type = "email"; emailIn.placeholder = "Email del gestore (già registrato)";
  const addBtn = gymEl("button", "primary-btn", "Aggiungi"); addBtn.style.width = "auto"; addBtn.style.padding = "12px 18px";
  addBtn.onclick = async function(){
    if(!emailIn.value.trim()) return;
    try {
      const { data, error } = await supabaseClient.rpc("admin_add_gym_staff", { p_gym: g.id, p_email: emailIn.value.trim() });
      if(error) throw error;
      toast(data + " ora è gestore"); emailIn.value = ""; refreshStaff();
    } catch(e){ toast((e && e.message) || "Non riuscito"); }
  };
  addRow.appendChild(emailIn); addRow.appendChild(addBtn);
  card.appendChild(addRow);
  async function refreshStaff(){
    staffList.innerHTML = "";
    try {
      const { data } = await supabaseClient.rpc("admin_list_gym_staff", { p_gym: g.id });
      (data || []).forEach(function(s){
        const r = gymEl("div", "gym-staff-row");
        r.appendChild(gymEl("span", null, (s.name || "Utente") + " · " + s.email));
        const rm = gymEl("button", "gym-quick-btn", "Rimuovi");
        rm.onclick = async function(){
          await supabaseClient.from("gym_staff").delete().eq("gym_id", g.id).eq("user_id", s.user_id);
          refreshStaff(); initGymFeatures();
        };
        r.appendChild(rm); staffList.appendChild(r);
      });
      if(!data || !data.length) staffList.appendChild(gymEl("div", "gym-desc", "Nessun gestore ancora"));
    } catch(e){}
  }
  refreshStaff();

  // Premio
  card.appendChild(gymEl("div", "gym-admin-sub", "Premio e countdown"));
  card.appendChild(buildAdminPrizeEditor(g, prize));
  return card;
}

function buildAdminPrizeEditor(g, prize){
  const box = gymEl("div", "gym-prize-editor");
  const titleIn = gymEl("input"); titleIn.type = "text"; titleIn.value = prize ? prize.title : "Premio speciale";
  const descIn = gymEl("input"); descIn.type = "text"; descIn.value = prize ? (prize.description || "") : "";
  descIn.placeholder = "Cos'è il premio? (visibile agli iscritti)";
  const endIn = gymEl("input"); endIn.type = "datetime-local"; endIn.value = prize ? gymToLocalInput(prize.ends_at) : "2026-12-30T00:00";
  const actSel = gymEl("select");
  [["true", "Attivo (visibile agli iscritti)"], ["false", "Nascosto"]].forEach(function(o){
    const op = gymEl("option", null, o[1]); op.value = o[0]; if(prize && String(prize.active) === o[0]) op.selected = true; actSel.appendChild(op);
  });
  box.appendChild(adminField("Titolo del premio", titleIn));
  box.appendChild(adminField("Descrizione", descIn));
  box.appendChild(adminField("Scadenza countdown (ora italiana)", endIn));
  box.appendChild(adminField("Visibilità", actSel));

  const status = gymEl("div", "gym-desc");
  status.textContent = prize && prize.drawn_at
    ? "Vincitore: " + (prize.winner_name || "—") + " (estratto il " + new Date(prize.drawn_at).toLocaleString("it-IT") + ")"
    : "Nessun vincitore ancora: l'estrazione parte da sola alla scadenza.";
  box.appendChild(status);

  const save = gymEl("button", "primary-btn", prize ? "Salva premio" : "Crea premio"); save.style.padding = "12px";
  save.onclick = async function(){
    if(!endIn.value){ toast("Imposta la scadenza"); return; }
    const payload = { title: titleIn.value.trim() || "Premio speciale", description: descIn.value.trim() || null, ends_at: new Date(endIn.value).toISOString(), active: actSel.value === "true" };
    try {
      const res = prize
        ? await supabaseClient.from("gym_prizes").update(payload).eq("id", prize.id)
        : await supabaseClient.from("gym_prizes").insert(Object.assign({ gym_id: g.id }, payload));
      if(res.error) throw res.error;
      toast("Premio salvato"); loadAdminGyms();
    } catch(e){ toast("Salvataggio non riuscito"); }
  };
  box.appendChild(save);

  if(prize){
    const row = gymEl("div", "gym-quick");
    const draw = gymEl("button", "gym-quick-btn", "🎲 Estrai ora");
    draw.onclick = async function(){
      if(!window.confirm("Estrarre ora un vincitore a caso tra gli iscritti? Sostituisce l'eventuale vincitore attuale.")) return;
      try {
        const { data, error } = await supabaseClient.rpc("admin_draw_gym_prize", { p_prize: prize.id });
        if(error) throw error;
        toast(data && data.drawn ? "Vincitore: " + data.winner_name : "Nessun iscritto idoneo");
        loadAdminGyms();
      } catch(e){ toast("Estrazione non riuscita"); }
    };
    const clear = gymEl("button", "gym-quick-btn", "↺ Azzera vincitore");
    clear.onclick = async function(){
      if(!window.confirm("Azzerare il vincitore? Se la scadenza è già passata, alla prossima apertura dell'app verrà estratto di nuovo.")) return;
      try {
        const { error } = await supabaseClient.rpc("admin_clear_gym_prize_winner", { p_prize: prize.id });
        if(error) throw error;
        toast("Vincitore azzerato"); loadAdminGyms();
      } catch(e){ toast("Non riuscito"); }
    };
    row.appendChild(draw); row.appendChild(clear);
    box.appendChild(row);
  }
  return box;
}

async function adminCreateGym(){
  const nameEl = document.getElementById("newGymName");
  const codeEl = document.getElementById("newGymCode");
  const name = nameEl ? nameEl.value.trim() : "";
  const code = codeEl ? codeEl.value.trim().toUpperCase() : "";
  if(!name || !code){ toast("Inserisci nome e codice"); return; }
  try {
    const { error } = await supabaseClient.from("gyms").insert({ name: name, code: code });
    if(error) throw error;
    nameEl.value = ""; codeEl.value = "";
    toast("Palestra creata"); loadAdminGyms();
  } catch(e){ toast(e && e.code === "23505" ? "Questo codice esiste già" : "Creazione non riuscita"); }
}

// Se il profilo è stato caricato prima di questo script (sessione già pronta), riallinea le funzioni palestra
window.addEventListener("load", function(){
  try { if(typeof currentUser !== "undefined" && currentUser && !myGymMemberships.length && !myStaffGyms.length) initGymFeatures(); } catch(e){}
});
