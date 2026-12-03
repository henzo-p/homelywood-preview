(() => {
  const $ = id => document.getElementById(id);
  const words = {
    it:{intro:"Installa Homelywood sul tuo dispositivo. Questa è una preview: gli aggiornamenti automatici non sono ancora attivi.",install:"Installa Homelywood",help:"Su iPhone/iPad: apri in Safari, Condividi → Aggiungi alla schermata Home. Sugli altri dispositivi usa il menu di installazione del browser, se disponibile.",installed:"Homelywood è aperta in modalità app.",heading:"Prova notifiche",description:"Invia una notifica locale di prova. Non registra il dispositivo e non attiva notifiche promozionali o remote.",test:"Prova notifica locale",initial:"Nessun invio remoto attivo.",unsupported:"Notifiche non disponibili qui. Su iPhone/iPad installa e apri l’app dalla schermata Home.",denied:"Permesso non concesso. Puoi cambiarlo nelle impostazioni del dispositivo o del sito.",waiting:"Service Worker in preparazione. Riprova tra qualche secondo.",sent:"Notifica locale richiesta al sistema.",error:"Non è stato possibile mostrare la notifica.",body:"Homelywood Connect: notifica locale di prova.",back:"Torna alla home"},
    en:{intro:"Install Homelywood on your device. This is a preview: automatic updates are not active yet.",install:"Install Homelywood",help:"On iPhone/iPad: open Safari, Share → Add to Home Screen. On other devices use the browser installation menu if available.",installed:"Homelywood is open in app mode.",heading:"Notification test",description:"Show a local test notification. This does not register your device or enable promotional or remote notifications.",test:"Test local notification",initial:"No remote notifications enabled.",unsupported:"Notifications are unavailable here. On iPhone/iPad install and open the app from your Home Screen.",denied:"Permission not granted. Change it in your device or site settings.",waiting:"Service Worker is getting ready. Try again shortly.",sent:"Local notification requested from the system.",error:"Could not display the notification.",body:"Homelywood Connect: local test notification.",back:"Back to home"}
  };
  let lang="it";try { if(localStorage.getItem("hw_lang")==="en")lang="en"; } catch (_) {}
  let deferred=null, status="initial";
  const standalone=()=>window.matchMedia("(display-mode: standalone)").matches || navigator.standalone===true;
  function render(){const t=words[lang];document.documentElement.lang=lang;$("language").textContent=lang==="it"?"EN":"IT";for(const [id,key] of Object.entries({intro:"intro",install:"install",testHeading:"heading",testDescription:"description",test:"test",back:"back"}))$(id).textContent=t[key];$("installHelp").textContent=standalone()?t.installed:t.help;$("install").hidden=!deferred||standalone();$("install").style.display=$("install").hidden?"none":"";$("status").textContent=t[status];}
  window.addEventListener("beforeinstallprompt",e=>{e.preventDefault();deferred=e;render()});
  window.addEventListener("appinstalled",()=>{deferred=null;render()});
  $("language").addEventListener("click",()=>{lang=lang==="it"?"en":"it";try{localStorage.setItem("hw_lang",lang)}catch(_){}render()});
  $("install").addEventListener("click",async()=>{if(!deferred)return;const prompt=deferred;deferred=null;try{await prompt.prompt();await prompt.userChoice}catch(_){}render()});
  $("test").addEventListener("click",async()=>{
    $("test").disabled=true;
    try{
      if(!window.isSecureContext||!("Notification" in window)||!("serviceWorker" in navigator)){status="unsupported";return;}
      const permission=Notification.permission==="default"?await Notification.requestPermission():Notification.permission;
      if(permission!=="granted"){status="denied";return;}
      const reg=await navigator.serviceWorker.getRegistration("/");
      if(!reg||!reg.active){status="waiting";return;}
      await reg.showNotification("Homelywood",{body:words[lang].body,icon:"/assets/pwa/icon-192.png",data:{url:"/connect.html"}});
      status="sent";
    }catch(_){status="error";}finally{$("test").disabled=false;render();}
  });
  render();
})();
