// ================= COOKIE BANNER =================
// Mostra il banner se l'Utente non ha ancora scelto; "Rifiuta" blocca anche
// il caricamento dei font esterni (Google Fonts) al prossimo avvio (vedi lo
// script inline in index.html <head> che legge la stessa chiave).
function handleCookieChoice(value){
  try { localStorage.setItem("sweatCookieConsent", value); } catch(e){}
  const banner = document.getElementById("cookieBanner");
  if(banner) banner.classList.add("hidden");
  if(value === "rejected"){
    // Rimuove i font Google già caricati in questa sessione, se presenti.
    document.querySelectorAll('link[href*="fonts.googleapis.com"], link[href*="fonts.gstatic.com"]').forEach(function(l){ l.remove(); });
  }
}

(function initCookieBanner(){
  let consent = null;
  try { consent = localStorage.getItem("sweatCookieConsent"); } catch(e){}
  if(!consent){
    document.addEventListener("DOMContentLoaded", function(){
      const banner = document.getElementById("cookieBanner");
      if(banner) banner.classList.remove("hidden");
    });
  }
})();

// ================= ACCESSIBILITÀ: navigazione da tastiera =================
// Molti elementi dell'interfaccia sono <div>/<span> cliccabili (onclick) per
// motivi di stile, quindi non sono raggiungibili con Tab né attivabili con
// Invio/Spazio di default. Questa funzione li rende accessibili da tastiera
// automaticamente, sia quelli già presenti sia quelli aggiunti dopo (feed,
// commenti, chat, ecc. vengono ricreati dinamicamente da JS).
function enhanceKeyboardAccessibility(root){
  const scope = root || document;
  const clickable = scope.querySelectorAll('[onclick]:not([data-a11y-done])');
  clickable.forEach(function(el){
    const tag = el.tagName;
    if(tag === "BUTTON" || tag === "A" || tag === "INPUT" || tag === "SELECT" || tag === "TEXTAREA"){
      el.setAttribute("data-a11y-done", "1");
      return;
    }
    if(!el.hasAttribute("tabindex")) el.setAttribute("tabindex", "0");
    if(!el.hasAttribute("role")) el.setAttribute("role", "button");
    el.addEventListener("keydown", function(e){
      if(e.key === "Enter" || e.key === " " || e.key === "Spacebar"){
        e.preventDefault();
        el.click();
      }
    });
    el.setAttribute("data-a11y-done", "1");
  });
}

(function initKeyboardAccessibility(){
  document.addEventListener("DOMContentLoaded", function(){
    enhanceKeyboardAccessibility();
    // L'interfaccia ricrea continuamente parti del DOM (feed, chat, commenti...):
    // osserviamo i cambi e ri-applichiamo l'enhancer solo ai nuovi elementi.
    const observer = new MutationObserver(function(mutations){
      let shouldRun = false;
      mutations.forEach(function(m){ if(m.addedNodes && m.addedNodes.length) shouldRun = true; });
      if(shouldRun) enhanceKeyboardAccessibility();
    });
    observer.observe(document.body, { childList: true, subtree: true });
  });
})();
