import { WebApp } from './app.js';
import { consumeInvitation } from './api.js';
import './theme.css';
import './style.css';
import { mountPublicPage } from './public-pages.js';
import { mountPublicDinner } from './public-dinner.js';
import './public-dinner.css';
import { mountChildInvitationPage } from './child-invitation-page.js';
import { browserSignOutKey } from './browser-sign-out.js';
import './public-pages.css';
const root=document.getElementById('app');
if(root && !mountPublicDinner(root) && !mountPublicPage(root) && !mountChildInvitationPage(root)) {
  const token=consumeInvitation(window.location,window.history);
  const app=new WebApp(root,undefined,undefined,token);
  if(document.visibilityState==='hidden')app.suspendForHistory();else void app.start();
  window.addEventListener('hashchange',()=>{
    const replacement=consumeInvitation(window.location,window.history);
    if(replacement!==null)app.openInvitation(replacement);
  });
  window.setInterval(()=>app.checkExpiry(),1000);
  window.addEventListener('pagehide',()=>app.suspendForHistory());
  window.addEventListener('pageshow',event=>{if(event.persisted&&document.visibilityState==='visible')app.resumeWithFreshAuthority();});
  window.addEventListener('offline',()=>app.concealOfflineInvitation());
  window.addEventListener('online',()=>void app.start());
  window.addEventListener('storage',event=>{if(event.key===browserSignOutKey&&event.newValue==='1')void app.start();});
  document.addEventListener('visibilitychange',()=>{
    if(document.visibilityState==='hidden')app.suspendForHistory();
    else if(document.visibilityState==='visible')app.resumeWithFreshAuthority();
  });
}
