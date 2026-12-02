// ================= NOTIFICHE PUSH VERE =================
// Nota: funzionano su Android/Chrome senza installare nulla.
// Su iPhone (Safari) servono iOS 16.4+ E l'app aggiunta alla
// schermata Home (Condividi -> Aggiungi a Home) prima che il
// permesso venga concesso: e' un limite di Apple, non nostro.

const VAPID_PUBLIC_KEY = "BJzXBoIZSnErUwuOnxwqoz6zHFg5nbY16Dg8cdNKBs9jczg_rZEsxn7yEOinI4t4xhDOoA7PFJx5laCSEEW-ol4";

function urlBase64ToUint8Array(base64String){
  const padding = "=".repeat((4 - base64String.length % 4) % 4);
  const base64 = (base64String + padding).replace(/-/g, "+").replace(/_/g, "/");
  const rawData = atob(base64);
  const outputArray = new Uint8Array(rawData.length);
  for (let i = 0; i < rawData.length; i++) outputArray[i] = rawData.charCodeAt(i);
  return outputArray;
}

async function registerServiceWorker(){
  if(!("serviceWorker" in navigator)) return null;
  try {
    return await navigator.serviceWorker.register("/service-worker.js");
  } catch(e){ return null; }
}

async function enablePushNotifications(){
  if(!("Notification" in window) || !("serviceWorker" in navigator) || !("PushManager" in window)){
    toast("Le notifiche push non sono supportate su questo browser");
    return;
  }
  if(!currentUser || !supabaseClient){
    toast("Devi accedere prima");
    return;
  }

  try {
    const permission = await Notification.requestPermission();
    if(permission !== "granted"){
      toast("Permesso notifiche non concesso");
      return;
    }

    const reg = await registerServiceWorker();
    if(!reg){ toast("Impossibile registrare il service worker"); return; }

    let sub = await reg.pushManager.getSubscription();
    if(!sub){
      sub = await reg.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: urlBase64ToUint8Array(VAPID_PUBLIC_KEY)
      });
    }

    const subJson = sub.toJSON();
    await supabaseClient.from("push_subscriptions").upsert({
      user_id: currentUser.id,
      endpoint: subJson.endpoint,
      p256dh: subJson.keys.p256dh,
      auth_key: subJson.keys.auth
    }, { onConflict: "user_id,endpoint" });

    toast("Notifiche push attivate!");
    setPushButtonState(true);
  } catch(e){
    toast("Attivazione non riuscita, riprova");
  }
}

// Disattiva le notifiche push: annulla l'iscrizione nel browser e cancella la
// riga corrispondente su Supabase, così il server smette di inviarci notifiche.
async function disablePushNotifications(){
  if(!currentUser || !supabaseClient) return;
  try {
    const reg = await registerServiceWorker();
    const sub = reg && await reg.pushManager.getSubscription();
    if(sub){
      const endpoint = sub.endpoint;
      await sub.unsubscribe().catch(function(){});
      await supabaseClient.from("push_subscriptions").delete().eq("user_id", currentUser.id).eq("endpoint", endpoint);
    }
    toast("Notifiche push disattivate");
    setPushButtonState(false);
  } catch(e){
    toast("Disattivazione non riuscita, riprova");
  }
}

function setPushButtonState(active){
  const btn = document.getElementById("pushEnableBtn");
  if(!btn) return;
  if(active){
    btn.textContent = "Disattiva notifiche push";
    btn.onclick = disablePushNotifications;
  } else {
    btn.textContent = "Attiva notifiche push";
    btn.onclick = enablePushNotifications;
  }
}

// All'avvio controlliamo se c'è già un'iscrizione attiva (es. riaperta su
// un altro dispositivo o sessione precedente) per mostrare subito lo stato
// corretto del pulsante, invece di segnarlo sempre come "da attivare".
async function refreshPushButtonState(){
  if(!("serviceWorker" in navigator) || !("PushManager" in window)) return;
  try {
    const reg = await navigator.serviceWorker.getRegistration();
    const sub = reg && await reg.pushManager.getSubscription();
    setPushButtonState(!!sub);
  } catch(e){ /* niente da fare, resta lo stato di default */ }
}

// Registra il service worker da subito (silenzioso, non chiede ancora il permesso:
// quello parte solo quando l'utente preme il bottone, come richiesto dai browser)
if(typeof window !== "undefined"){
  window.addEventListener("load", function(){
    registerServiceWorker();
    refreshPushButtonState();
  });
}
