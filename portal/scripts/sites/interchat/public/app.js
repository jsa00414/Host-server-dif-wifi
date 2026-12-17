// ɨռȶɛʀчат v2 client: web + PWA + Capacitor app share this file.
const $=id=>document.getElementById(id);
function setIcon(el,name){
  if(!el)return;
  el.innerHTML=`<svg class="icon" aria-hidden="true"><use href="#i-${name}"></use></svg>`;
}
function setCallStatus(text,video=callVideo){
  const label=$('callStatusText')||$('callStatus');
  label.textContent=text;
  const icon=$('callKindIcon');
  if(icon) icon.querySelector('use')?.setAttribute('href', video?'#i-call-video':'#i-call-accept');
}
const enc=new TextEncoder(), dec=new TextDecoder();
const b64=buf=>{const u=new Uint8Array(buf);let s='';for(let i=0;i<u.length;i+=32768)s+=String.fromCharCode(...u.subarray(i,i+32768));return btoa(s)};
const unb64=s=>Uint8Array.from(atob(s),c=>c.charCodeAt(0));
let me=null, contacts={}, groups={}, blocked=new Set(), inviteLinked=new Set();
let current=null; // {kind:'contact'|'group', id}
let privateKey=null, sharedKeys={}, groupKeys={}, vaultKey=null, saveTimer=null;
let pc=null, dc=null, callPc=null, localStream=null, replyTo=null, recorder=null, recordChunks=[], lastTyping=0;

const apiBase=()=>(localStorage.getItem('server')||'').replace(/\/$/,'');
async function api(path,opts={}){
  const r=await fetch(apiBase()+path,{...opts,headers:{'Content-Type':'application/json',...(me?.token?{Authorization:'Bearer '+me.token}:{})}});
  const d=await r.json().catch(()=>({})); if(!r.ok)throw new Error(d.error||r.status); return d;
}
// ---- Encrypted vault: identity + history encrypted at rest with passphrase (PBKDF2 + AES-GCM)
async function deriveVaultKey(passphrase,salt){
  const base=await crypto.subtle.importKey('raw',enc.encode(passphrase),'PBKDF2',false,['deriveKey']);
  return crypto.subtle.deriveKey({name:'PBKDF2',salt,iterations:210000,hash:'SHA-256'},base,{name:'AES-GCM',length:256},true,['encrypt','decrypt']);
}
function save(){
  if(!vaultKey||!me)return; clearTimeout(saveTimer);
  saveTimer=setTimeout(async()=>{
    const vault=JSON.parse(localStorage.getItem('vault'));
    const iv=crypto.getRandomValues(new Uint8Array(12));
    const ct=await crypto.subtle.encrypt({name:'AES-GCM',iv},vaultKey,enc.encode(JSON.stringify({me,contacts,groups,blocked:[...blocked],inviteLinked:[...inviteLinked]})));
    localStorage.setItem('vault',JSON.stringify({salt:vault.salt,iv:b64(iv),ciphertext:b64(ct)}));
  },150);
}
async function unlockVault(passphrase){
  const vault=JSON.parse(localStorage.getItem('vault'));
  vaultKey=await deriveVaultKey(passphrase,unb64(vault.salt));
  const pt=await crypto.subtle.decrypt({name:'AES-GCM',iv:unb64(vault.iv)},vaultKey,unb64(vault.ciphertext));
  ({me,contacts,groups,blocked,inviteLinked}=JSON.parse(dec.decode(pt))); blocked=new Set(blocked||[]); inviteLinked=new Set(inviteLinked||[]);
}
async function createVault(passphrase){
  const salt=crypto.getRandomValues(new Uint8Array(16));
  vaultKey=await deriveVaultKey(passphrase,salt);
  localStorage.setItem('vault',JSON.stringify({salt:b64(salt),iv:b64(new Uint8Array(12)),ciphertext:''}));
  save();
}
// Stay signed in: keep this device's vault key so reload skips the passphrase.
// The key is stored as a NON-EXTRACTABLE CryptoKey in IndexedDB — it can be
// used by this app on this device, but its raw bytes cannot be read back out
// of storage or copied to another device. (v21 stored the raw key in
// localStorage, where anyone with the browser profile could copy it and
// decrypt the vault without the passphrase; that legacy entry is removed.)
// Only on your own device — Lock clears it and asks for the passphrase again.
let sessionSaved=false;
function sessionDb(){
  return new Promise((resolve,reject)=>{
    const req=indexedDB.open('interchat-session',1);
    req.onupgradeneeded=()=>req.result.createObjectStore('keys');
    req.onsuccess=()=>resolve(req.result);
    req.onerror=()=>reject(req.error);
  });
}
async function sessionStore(mode,fn){
  const db=await sessionDb();
  return new Promise((resolve,reject)=>{
    const tx=db.transaction('keys',mode), store=tx.objectStore('keys');
    const req=fn(store);
    tx.oncomplete=()=>{db.close();resolve(req?.result)};
    tx.onerror=()=>{db.close();reject(tx.error)};
  });
}
async function clearSession(){
  sessionSaved=false;
  localStorage.removeItem('session'); // legacy v21 raw-key entry
  try{await sessionStore('readwrite',s=>s.delete('vaultKey'))}catch{}
}
async function saveSession(){
  try{
    // Re-import as non-extractable so no copy of the raw key remains usable.
    if(vaultKey.extractable){
      const raw=await crypto.subtle.exportKey('raw',vaultKey);
      vaultKey=await crypto.subtle.importKey('raw',raw,
        {name:'AES-GCM',length:256},false,['encrypt','decrypt']);
    }
    await sessionStore('readwrite',s=>s.put(vaultKey,'vaultKey'));
    localStorage.removeItem('session'); // legacy v21 raw-key entry
    sessionSaved=true;
  }catch{}
}
function endBootPending(){document.documentElement.classList.remove('boot-pending')}
async function restoreSession(){
  const vaultRaw=localStorage.getItem('vault');
  if(!vaultRaw){localStorage.removeItem('session');endBootPending();return false}
  try{
    const vault=JSON.parse(vaultRaw);
    let key=null;
    try{key=await sessionStore('readonly',s=>s.get('vaultKey'))}catch{}
    if(!key){
      // One-time migration from v21's localStorage entry: use it once, then
      // finishLogin() re-saves it as a non-extractable key and deletes it.
      const legacy=localStorage.getItem('session');
      if(!legacy){endBootPending();return false}
      key=await crypto.subtle.importKey('raw',unb64(JSON.parse(legacy).key),
        {name:'AES-GCM',length:256},true,['encrypt','decrypt']);
    }
    vaultKey=key;
    const pt=await crypto.subtle.decrypt({name:'AES-GCM',iv:unb64(vault.iv)},vaultKey,unb64(vault.ciphertext));
    ({me,contacts,groups,blocked,inviteLinked}=JSON.parse(dec.decode(pt))); blocked=new Set(blocked||[]); inviteLinked=new Set(inviteLinked||[]);
    sessionSaved=true;
    await finishLogin(); // re-saves the session in the new form
    endBootPending();
    return true;
  }catch{
    await clearSession();
    endBootPending();
    return false;
  }
}
// ---- Pairwise + group crypto
async function loadPrivate(){privateKey=await crypto.subtle.importKey('jwk',me.privateJwk,{name:'ECDH',namedCurve:'P-256'},true,['deriveKey'])}
async function sharedKey(name){
  if(sharedKeys[name])return sharedKeys[name];
  const pub=await crypto.subtle.importKey('jwk',contacts[name].publicKey,{name:'ECDH',namedCurve:'P-256'},true,[]);
  sharedKeys[name]=await crypto.subtle.deriveKey({name:'ECDH',public:pub},privateKey,{name:'AES-GCM',length:256},true,['encrypt','decrypt']);
  return sharedKeys[name];
}
async function groupKey(id){
  if(groupKeys[id])return groupKeys[id];
  groupKeys[id]=await crypto.subtle.importKey('raw',unb64(groups[id].keyB64),{name:'AES-GCM'},false,['encrypt','decrypt']);
  return groupKeys[id];
}
async function encryptWith(key,obj){
  const iv=crypto.getRandomValues(new Uint8Array(12));
  const ct=await crypto.subtle.encrypt({name:'AES-GCM',iv},key,enc.encode(JSON.stringify(obj)));
  return {iv:b64(iv),ciphertext:b64(ct)};
}
async function decryptWith(key,env){
  const pt=await crypto.subtle.decrypt({name:'AES-GCM',iv:unb64(env.iv)},key,unb64(env.ciphertext));
  return JSON.parse(dec.decode(pt));
}
const encryptFor=async(name,obj)=>encryptWith(await sharedKey(name),obj);
const decryptFrom=async(name,env)=>decryptWith(await sharedKey(name),env);
async function sendEnvelope(to,type,obj,groupId=null){
  const env=groupId?await encryptWith(await groupKey(groupId),obj):await encryptFor(to,obj);
  if(type==='message'&&!groupId&&dc?.readyState==='open'&&current?.kind==='contact'&&current.id===to){
    dc.send(JSON.stringify(env)); return 'p2p';
  }
  const notify = type==='message' || (obj?.kind==='call-signal' && !!(obj.signal?.sdp || obj.signal?.hangup));
  await api('/api/messages',{method:'POST',body:JSON.stringify({to,type,groupId,notify,...env})}); return 'relay';
}
const defaultPrefs={notifications:true,readReceipts:true,disappear:'0'};
function loadPrefs(){
  try{return {...defaultPrefs,...JSON.parse(localStorage.getItem('interchatPrefs')||'{}')}}
  catch{return {...defaultPrefs}}
}
let prefs=loadPrefs();
function savePrefs(){localStorage.setItem('interchatPrefs',JSON.stringify(prefs))}
async function enablePush(){
  try{
    if(!prefs.notifications) return;
    if(!('serviceWorker' in navigator) || !('PushManager' in window) || !me) return;
    const perm = await Notification.requestPermission();
    if(perm!=='granted') return;
    const {publicKey}=await api('/api/push/key');
    if(!publicKey) return;
    const reg=await navigator.serviceWorker.ready;
    const padded=publicKey.replace(/-/g,'+').replace(/_/g,'/')+'='.repeat((4-publicKey.length%4)%4);
    const key=Uint8Array.from(atob(padded), c=>c.charCodeAt(0));
    let sub=await reg.pushManager.getSubscription();
    if(!sub) sub=await reg.pushManager.subscribe({userVisibleOnly:true, applicationServerKey:key});
    await api('/api/push/subscribe',{method:'POST',body:JSON.stringify(sub)});
  }catch(e){console.warn('push subscribe failed', e)}
}
// ---- Chat list + rendering
const chatObj=()=>current?(current.kind==='group'?groups[current.id]:contacts[current.id]):null;
function chatTitle(kind,id){
  if(kind==='group')return groups[id]?.name||'Group';
  const profile=contacts[id]?.profile||{};
  const display=(profile.displayName||'').trim();
  return display&&display!==id?display:'@'+id;
}
function lastPreview(chat,kind,id){
  const m=(chat.messages||[]).at(-1);
  if(!m){
    if(kind==='contact'&&contacts[id]?.online)return 'Online';
    if(kind==='contact'&&contacts[id]?.lastSeen)return 'Last seen '+formatChatTime(contacts[id].lastSeen);
    return 'No messages yet';
  }
  if(m.deleted)return 'Message deleted';
  const body=m.kind==='file'&&m.mime?.startsWith('image/')?(m.text||'Photo'):(m.text||('📎 '+(m.fileName||'file')));
  if(kind==='group'&&m.from!==me?.username)return m.from+': '+body;
  return (m.from===me?.username?'You: ':'')+body;
}
function formatChatTime(ts){
  if(!ts)return '';
  const d=new Date(ts), now=new Date();
  if(d.toDateString()===now.toDateString())return d.toLocaleTimeString([], {hour:'numeric',minute:'2-digit'});
  const yesterday=new Date(now); yesterday.setDate(now.getDate()-1);
  if(d.toDateString()===yesterday.toDateString())return 'Yesterday';
  if(now-d<6*86400000)return d.toLocaleDateString([], {weekday:'short'});
  return d.toLocaleDateString([], {month:'short',day:'numeric'});
}
function chatIsVisible(chat){
  if(!current||chatObj()!==chat)return false;
  if(window.matchMedia('(max-width:820px)').matches&&!document.body.classList.contains('chat-open'))return false;
  return document.visibilityState==='visible';
}
function renderContacts(){
  const box=$('contacts'); box.innerHTML='';
  const q=($('chatSearch')?.value||'').toLowerCase();
  const row=(avatar,name,preview,time,online,selected,unread,onclick,onhold)=>{
    const b=document.createElement('button'); b.className='contact'+(selected?' active':'')+(unread?' unread':'');
    b.innerHTML=`<span class="avatar">${avatar}${online?'<span class="dot"></span>':''}</span>
      <span class="grow"><div class="name"></div><div class="preview"></div></span>
      <span class="metaCol"><span class="time"></span><span class="unreadBadge hidden"></span></span>`;
    b.querySelector('.name').textContent=name;
    const previewEl=b.querySelector('.preview');
    previewEl.textContent=preview;
    if(preview==='Online')previewEl.classList.add('online');
    b.querySelector('.time').textContent=time||'';
    const badge=b.querySelector('.unreadBadge');
    if(unread){badge.classList.remove('hidden'); badge.textContent=unread>99?'99+':String(unread)}
    let held=false, timer=null;
    const clearHold=()=>{clearTimeout(timer); timer=null};
    const startHold=()=>{
      held=false;
      clearHold();
      timer=setTimeout(()=>{held=true; onhold?.()}, 480);
    };
    b.addEventListener('pointerdown',startHold);
    b.addEventListener('touchstart',startHold,{passive:true});
    b.addEventListener('pointerup',clearHold);
    b.addEventListener('pointercancel',clearHold);
    b.addEventListener('pointerleave',clearHold);
    b.addEventListener('touchend',clearHold);
    b.addEventListener('touchcancel',clearHold);
    b.oncontextmenu=e=>{e.preventDefault(); onhold?.()};
    b.onclick=e=>{if(held){e.preventDefault(); held=false; return} onclick()};
    box.append(b);
  };
  const contactNames=Object.keys(contacts).filter(n=>!q||n.includes(q)||(contacts[n].profile?.displayName||'').toLowerCase().includes(q))
    .sort((a,b)=>((contacts[b].messages||[]).at(-1)?.ts||0)-((contacts[a].messages||[]).at(-1)?.ts||0)||a.localeCompare(b));
  const groupEntries=Object.entries(groups).filter(([,g])=>!q||g.name.toLowerCase().includes(q))
    .sort((a,b)=>((b[1].messages||[]).at(-1)?.ts||0)-((a[1].messages||[]).at(-1)?.ts||0)||a[1].name.localeCompare(b[1].name));
  const items=[
    ...contactNames.map(name=>({kind:'contact',id:name,ts:(contacts[name].messages||[]).at(-1)?.ts||0})),
    ...groupEntries.map(([id,g])=>({kind:'group',id,ts:(g.messages||[]).at(-1)?.ts||0}))
  ].sort((a,b)=>b.ts-a.ts||a.id.localeCompare(b.id));
  items.forEach(item=>{
    if(item.kind==='contact'){
      const c=contacts[item.id], last=(c.messages||[]).at(-1);
      row(c.profile?.avatar||'💬',
          chatTitle('contact',item.id)+(blocked.has(item.id)?' 🚫':''),
          lastPreview(c,'contact',item.id),
          last?formatChatTime(last.ts):'',
          c.online, current?.kind==='contact'&&current.id===item.id&&document.body.classList.contains('chat-open'),
          c.unread||0,
          ()=>select({kind:'contact',id:item.id}),
          ()=>openChatActions('contact',item.id));
    }else{
      const g=groups[item.id], last=(g.messages||[]).at(-1);
      row('👥',g.name,lastPreview(g,'group',item.id),
          last?formatChatTime(last.ts):'',
          false,current?.kind==='group'&&current.id===item.id&&document.body.classList.contains('chat-open'),
          g.unread||0,
          ()=>select({kind:'group',id:item.id}),
          ()=>openChatActions('group',item.id));
    }
  });
  $('chatsCount').textContent=items.length?String(items.length):'';
  if(!box.children.length)box.innerHTML=q
    ?'<div class="chatEmpty"><strong>No matches</strong><p>Try a different name or username.</p></div>'
    :'<div class="chatEmpty"><strong>No chats yet</strong><p>Tap the plus button to start a chat by username.</p></div>';
  renderContactBook();
}
function renderContactBook(){
  const box=$('contactBook'); if(!box)return;
  const q=($('contactSearch')?.value||'').trim().toLowerCase().replace(/^@/,'');
  const names=Object.keys(contacts).filter(n=>!q||n.includes(q)||(contacts[n].profile?.displayName||'').toLowerCase().includes(q))
    .sort((a,b)=>chatTitle('contact',a).localeCompare(chatTitle('contact',b),undefined,{sensitivity:'base'}));
  box.innerHTML='';
  const addSection=(title,group)=>{
    if(!group.length)return;
    const section=document.createElement('section'); section.className='contactGroup';
    const head=document.createElement('div'); head.className='contactGroupHead';
    head.innerHTML='<h2></h2><span></span>';
    head.querySelector('h2').textContent=title;
    head.querySelector('span').textContent=String(group.length);
    section.append(head);
    group.forEach(name=>{
      const c=contacts[name];
      const b=document.createElement('button');
      b.type='button';
      b.className='contactCard';
      b.innerHTML=`<span class="avatar">${c.profile?.avatar||'💬'}${c.online?'<span class="dot"></span>':''}</span>
        <span class="grow"><div class="name"></div><div class="handle"></div></span>
        <span class="contactState"></span>
        <span class="contactMsg" aria-hidden="true"><svg class="icon"><use href="#i-chat"></use></svg></span>`;
      b.querySelector('.name').textContent=chatTitle('contact',name)+(blocked.has(name)?' 🚫':'');
      b.querySelector('.handle').textContent='@'+name;
      const state=b.querySelector('.contactState');
      state.textContent=c.online?'Online':'Offline';
      if(c.online)state.classList.add('online');
      b.onclick=()=>select({kind:'contact',id:name});
      b.oncontextmenu=e=>{e.preventDefault(); openChatActions('contact',name)};
      section.append(b);
    });
    box.append(section);
  };
  addSection('Online', names.filter(n=>contacts[n].online));
  addSection('Offline', names.filter(n=>!contacts[n].online));
  const total=Object.keys(contacts).length;
  $('contactsCount').textContent=total?total+(total===1?' person':' people'):'';
  if(!names.length)box.innerHTML=q
    ?'<div class="chatEmpty"><strong>No matches</strong><p>Try a different name or username.</p></div>'
    :'<div class="chatEmpty"><strong>No contacts yet</strong><p>Add someone by username, or invite them. People who join with your invite appear here.</p></div>';
}
function renderChatHeader(){
  const avatar=$('chatAvatar');
  if(!current){
    avatar.classList.add('hidden');
    $('chatTitle').textContent='ɨռȶɛʀчат';
    renderChatSubtitle();
    return;
  }
  avatar.classList.remove('hidden');
  if(current.kind==='group'){
    avatar.textContent='👥';
    $('chatTitle').textContent=groups[current.id].name;
  }else{
    const profile=contacts[current.id]?.profile||{};
    avatar.textContent=profile.avatar||'💬';
    $('chatTitle').textContent=profile.displayName||('@'+current.id);
  }
  renderChatSubtitle();
}
function renderChatSubtitle(){
  const el=$('chatSubtitle');
  el.replaceChildren();
  if(!current){el.textContent='Select a chat to start messaging';return}
  if(current.kind==='group'){
    const members=groups[current.id].members||[];
    el.textContent=members.length+' members';
    return;
  }
  const c=contacts[current.id]||{};
  const dot=document.createElement('span');
  dot.className='presenceDot'+(c.online?' on':'');
  dot.setAttribute('aria-hidden','true');
  el.append(dot, document.createTextNode(c.online?'online':'offline'));
}
async function refreshContactPresence(name){
  try{
    const u=await api('/api/users/'+encodeURIComponent(name));
    if(!contacts[name])return;
    contacts[name].online=!!u.online;
    contacts[name].lastSeen=u.lastSeen||contacts[name].lastSeen;
    contacts[name].profile=u.profile||contacts[name].profile;
    if(current?.kind==='contact'&&current.id===name) renderChatHeader();
  }catch{}
}
function setDashboardOpen(open){
  $('dashboard').classList.toggle('hidden',!open);
  document.body.classList.toggle('dash-open',open);
  $('adminBtn').classList.toggle('active',open);
  if(open){
    ['railChats','railContacts','railInvites','railSettings'].forEach(id=>$(id).classList.remove('active'));
  }else{
    const view=!$('settingsView').classList.contains('hidden')?'settings':!$('invitesView').classList.contains('hidden')?'invites':!$('contactsView').classList.contains('hidden')?'contacts':'chats';
    $('railChats').classList.toggle('active',view==='chats');
    $('railContacts').classList.toggle('active',view==='contacts');
    $('railInvites').classList.toggle('active',view==='invites');
    $('railSettings').classList.toggle('active',view==='settings');
  }
  syncFab();
}
async function select(c){
  if(document.body.classList.contains('dash-open')) setDashboardOpen(false);
  current=c; document.body.classList.add('chat-open'); replyTo=null; $('replyBar').classList.add('hidden');
  syncFab();
  const isGroup=c.kind==='group';
  renderChatHeader();
  if(!isGroup) refreshContactPresence(c.id);
  const opened=chatObj(); if(opened){opened.unread=0; save()}
  if($('disappear')) $('disappear').value=prefs.disappear||'0';
  ['text','send','record'].forEach(id=>$(id).disabled=false);
  ['connectP2P','audioCall','videoCall'].forEach(id=>$(id).disabled=isGroup);
  $('blockBtn').classList.toggle('hidden',isGroup);
  $('blockBtn').textContent=blocked.has(c.id)?'Unblock':'Block';
  renderMessages();
}
function renderMessages(){
  const box=$('messages'); box.innerHTML=''; if(!current)return;
  const q=$('search').value.toLowerCase();
  (chatObj().messages||[]).filter(m=>!q||(m.text||m.fileName||'').toLowerCase().includes(q)).forEach(m=>{
    const d=document.createElement('div'); d.className='msg '+(m.from===me.username?'me':'them');
    if(m.deleted){d.classList.add('deleted'); d.textContent='This message was deleted';}
    else{
      if(m.replyText){const r=document.createElement('div');r.className='quote';r.textContent=m.replyText;d.append(r)}
      if(m.kind==='file'&&m.mime?.startsWith('image/')){
        d.classList.add('photo');
        const img=document.createElement('img'); img.src=m.dataUrl; img.alt=m.fileName||'Photo';
        img.onclick=e=>{e.stopPropagation(); openPhotoViewer(m.dataUrl)};
        d.append(img);
      }
      else if(m.kind==='file'&&m.mime?.startsWith('audio/')){const a=document.createElement('audio');a.controls=true;a.src=m.dataUrl;d.append(a)}
      else if(m.kind==='file'){const a=document.createElement('a');a.href=m.dataUrl;a.download=m.fileName;a.textContent='📎 '+m.fileName;d.append(a)}
      if(m.text){const t=document.createElement('div');t.className=m.kind==='file'?'caption':'';t.textContent=(current.kind==='group'&&m.from!==me.username?m.from+': ':'')+m.text;d.append(t)}
      if(m.reactions&&Object.keys(m.reactions).length) d.append(reactionChips(m));
    }
    const meta=document.createElement('div'); meta.className='meta';
    meta.textContent=new Date(m.ts).toLocaleTimeString([], {hour:'2-digit',minute:'2-digit'})
      +(m.from===me.username?(m.read?' ✓✓':' ✓'):'')+(m.expiresAt?' ⏳':'');
    d.append(meta);
    d.onclick=()=>messageActions(m);
    box.append(d);
  });
  box.scrollTop=box.scrollHeight; renderContacts();
}
function closeActionSheet(){$('actionSheet').classList.add('hidden')}
const REACTION_CHOICES=['❤️','👍','😂','😮','😢','🙏'];
function reactionChips(m){
  const counts={};
  Object.entries(m.reactions||{}).forEach(([user,emoji])=>{
    counts[emoji]??={count:0,mine:false};
    counts[emoji].count++;
    if(user===me.username) counts[emoji].mine=true;
  });
  const row=document.createElement('div'); row.className='reactions';
  Object.entries(counts).forEach(([emoji,info])=>{
    const chip=document.createElement('button');
    chip.type='button';
    chip.className='reactionChip'+(info.mine?' mine':'');
    chip.textContent=info.count>1?emoji+' '+info.count:emoji;
    chip.onclick=e=>{e.stopPropagation(); setReaction(m,emoji)};
    row.append(chip);
  });
  return row;
}
async function setReaction(m,emoji){
  if(!m||m.deleted)return;
  m.reactions??={};
  const next=m.reactions[me.username]===emoji?'':emoji;
  if(next) m.reactions[me.username]=next;
  else delete m.reactions[me.username];
  save(); renderMessages();
  await broadcast({kind:'reaction',targetId:m.id,emoji:next});
}
function openActionSheet(title, actions, reactTo=null){
  $('actionTitle').textContent=title;
  const bar=$('reactionBar'); bar.innerHTML='';
  bar.classList.toggle('hidden',!reactTo);
  if(reactTo){
    REACTION_CHOICES.forEach(emoji=>{
      const b=document.createElement('button');
      b.type='button';
      b.className='reactionPick'+(reactTo.reactions?.[me.username]===emoji?' active':'');
      b.textContent=emoji;
      b.setAttribute('aria-label','React '+emoji);
      b.onclick=async()=>{closeActionSheet(); await setReaction(reactTo,emoji)};
      bar.append(b);
    });
  }
  const box=$('actionButtons'); box.innerHTML='';
  actions.forEach(action=>{
    const b=document.createElement('button');
    b.type='button';
    b.className=action.danger?'dangerText':'ghost';
    b.textContent=action.label;
    b.onclick=async()=>{closeActionSheet(); await action.run()};
    box.append(b);
  });
  $('actionSheet').classList.remove('hidden');
}
function clearOpenChat(){
  current=null; replyTo=null;
  $('replyBar').classList.add('hidden');
  document.body.classList.remove('chat-open');
  syncFab();
  $('messages').innerHTML=`<div class="welcome"><div class="welcomeIcon"><svg class="icon" aria-hidden="true"><use href="#i-lock"></use></svg></div><h2>Your messages are end-to-end encrypted</h2><p>Select a chat on the left, or start a new one by username.<br>Tap a message to reply, react, or delete it.</p></div>`;
  ['text','send','record','connectP2P','audioCall','videoCall'].forEach(id=>$(id).disabled=true);
  renderChatHeader();
}
function deleteMessageForMe(m){
  const chat=chatObj(); if(!chat)return;
  chat.messages=(chat.messages||[]).filter(item=>item.id!==m.id);
  save(); renderMessages();
}
async function deleteMessageForEveryone(m){
  if(!m||m.from!==me.username||m.deleted)return;
  m.deleted=true; m.text=''; m.dataUrl=null; m.fileName=null; save(); renderMessages();
  await broadcast({kind:'delete',targetId:m.id});
}
function deleteChat(kind,id){
  const label=kind==='group'?(groups[id]?.name||'this group'):('@'+id);
  if(!confirm('Delete '+label+'? Messages in this chat will be removed from this device.'))return;
  if(kind==='group'){delete groups[id]; delete groupKeys[id]}
  else{delete contacts[id]; delete sharedKeys[id]; inviteLinked.add(id)}
  if(current?.kind===kind&&current.id===id) clearOpenChat();
  save(); renderContacts();
}
function openChatActions(kind,id){
  const label=kind==='group'?(groups[id]?.name||'Group'):('@'+id);
  openActionSheet(label,[
    {label:'Open chat', run:()=>select({kind,id})},
    {label:'Delete chat', danger:true, run:()=>deleteChat(kind,id)},
  ]);
}
function messageActions(m){
  const actions=[];
  if(!m.deleted){
    actions.push({label:'Reply', run:()=>{
      replyTo=m; $('replyBar').textContent='Replying to: '+(m.text||m.fileName||'message');
      $('replyBar').classList.remove('hidden'); $('text').focus();
    }});
  }
  actions.push({label:'Delete for me', danger:true, run:()=>deleteMessageForMe(m)});
  if(m.from===me.username&&!m.deleted)
    actions.push({label:'Delete for everyone', danger:true, run:()=>deleteMessageForEveryone(m)});
  openActionSheet('Message', actions, m.deleted?null:m);
}
function addMessage(chat,msg){
  chat.messages??=[];
  chat.messages.push(msg);
  if(msg.from!==me?.username&&!chatIsVisible(chat)) chat.unread=(chat.unread||0)+1;
  else if(chatIsVisible(chat)) chat.unread=0;
  save();
  if(chatObj()===chat&&chatIsVisible(chat)) renderMessages();
  else renderContacts();
}
async function broadcast(obj){
  if(!current)return;
  if(current.kind==='group'){
    for(const member of groups[current.id].members)
      if(member!==me.username)await sendEnvelope(member,'message',obj,current.id);
  }else await sendEnvelope(current.id,'message',obj);
}
async function sendChatObject(obj){
  const secs=Number($('disappear').value);
  obj.id=crypto.randomUUID(); obj.ts=Date.now();
  if(secs)obj.expiresAt=Date.now()+secs*1000;
  if(replyTo){obj.replyText=(replyTo.text||replyTo.fileName||'message').slice(0,120);replyTo=null;$('replyBar').classList.add('hidden')}
  addMessage(chatObj(),{...obj,from:me.username});
  await broadcast(obj);
}
// ---- Incoming envelopes
async function ensureContact(name){
  if(!contacts[name]){
    const u=await api('/api/users/'+encodeURIComponent(name));
    contacts[name]={publicKey:u.publicKey,profile:u.profile,online:u.online,messages:[]}; save(); renderContacts();
  }
  return contacts[name];
}
async function syncInviteContacts(){
  if(!me)return;
  const names=new Set();
  try{
    const {invites}=await api('/api/invites');
    invites.forEach(invite=>{if(invite.usedBy) names.add(invite.usedBy)});
  }catch{}
  try{
    const self=await api('/api/users/'+encodeURIComponent(me.username));
    if(self.invitedBy) names.add(self.invitedBy);
    if(self.invitedBy) me.invitedBy=self.invitedBy;
  }catch{}
  if(me.invitedBy) names.add(me.invitedBy);
  let changed=false;
  for(const name of names){
    if(!name||name===me.username||blocked.has(name)) continue;
    if(contacts[name]){inviteLinked.add(name); continue}
    if(inviteLinked.has(name)) continue;
    try{
      await ensureContact(name);
      inviteLinked.add(name);
      changed=true;
    }catch{}
  }
  if(changed){save(); renderContacts()}
}
function findMessage(chat,id){return (chat?.messages||[]).find(m=>m.id===id)}
async function handleObject(from,obj,groupId){
  if(blocked.has(from))return;
  if(obj.kind==='group-invite'){
    groups[obj.groupId]={name:obj.name,members:obj.members,keyB64:obj.groupKey,messages:groups[obj.groupId]?.messages||[]};
    delete groupKeys[obj.groupId]; save(); renderContacts(); return;
  }
  const chat=groupId?groups[groupId]:contacts[from];
  if(!chat)return;
  if(obj.kind==='text'||obj.kind==='file'){
    addMessage(chat,{...obj,from});
    if(!groupId&&prefs.readReceipts)sendEnvelope(from,'signal',{kind:'receipt',targetId:obj.id}).catch(()=>{});
  }else if(obj.kind==='reaction'){
    const m=findMessage(chat,obj.targetId);
    if(m){
      m.reactions??={};
      const emoji=String(obj.emoji||'').slice(0,8);
      if(emoji) m.reactions[from]=emoji;
      else delete m.reactions[from];
      save(); renderMessages();
    }
  }else if(obj.kind==='delete'){
    const m=findMessage(chat,obj.targetId); if(m&&m.from===from){m.deleted=true;m.text='';m.dataUrl=null;save();renderMessages()}
  }else if(obj.kind==='receipt'){
    const m=findMessage(contacts[from],obj.targetId); if(m){m.read=true;save();renderMessages()}
  }else if(obj.kind==='typing'){
    if(current?.kind==='contact'&&current.id===from){
      $('typing').textContent=from+' is typing…';
      setTimeout(()=>$('typing').textContent='',2500);
    }
  }else if(obj.kind==='signal'){await handleSignal(from,obj.signal)}
  else if(obj.kind==='call-signal'){await handleCallSignal(from,obj.signal)}
}
async function handleEnvelope(env){
  if(blocked.has(env.from))return;
  await ensureContact(env.from);
  const obj=env.groupId
    ? await decryptWith(await groupKey(env.groupId),env)
    : await decryptFrom(env.from,env);
  await handleObject(env.from,obj,env.groupId);
}
async function poll(){
  if(!me)return;
  try{
    const {messages}=await api('/api/inbox'); const done=[];
    for(const m of messages){
      try{await handleEnvelope(m);done.push(m.id)}
      catch(e){console.warn('Decrypt failed (unknown group key?)',e);done.push(m.id)}
    }
    if(done.length)await api('/api/ack',{method:'POST',body:JSON.stringify({ids:done})});
  }catch(e){$('status').textContent='Connection problem: '+e.message}
}
async function heartbeat(){
  if(!me)return;
  try{
    await api('/api/presence',{method:'POST',body:'{}'});
    for(const name of Object.keys(contacts)){
      const u=await api('/api/users/'+encodeURIComponent(name));
      contacts[name].online=u.online;
      contacts[name].lastSeen=u.lastSeen||contacts[name].lastSeen;
    }
    renderContacts();
    if(current) renderChatSubtitle();
  }catch{}
}
setInterval(()=>{ // disappearing messages cleanup
  let changed=false;
  [...Object.values(contacts),...Object.values(groups)].forEach(chat=>{
    const before=(chat.messages||[]).length;
    chat.messages=(chat.messages||[]).filter(m=>!m.expiresAt||m.expiresAt>Date.now());
    if(chat.messages.length!==before)changed=true;
  });
  if(changed){save();renderMessages()}
},1000);
// ---- WebRTC peer-to-peer data channel (signaling itself is encrypted + relayed)
let rtcConfig={iceServers:[{urls:'stun:stun.l.google.com:19302'}]};
let pendingPeerIce=[], pendingCallIce=[];
async function loadIceConfig(){
  try{
    const r=await api('/api/ice');
    if(Array.isArray(r.iceServers)&&r.iceServers.length) rtcConfig={iceServers:r.iceServers};
  }catch{}
}
async function addPeerCandidate(candidate){
  if(!pc||!pc.remoteDescription){pendingPeerIce.push(candidate);return}
  try{await pc.addIceCandidate(candidate)}catch{}
}
async function flushPeerIce(){
  const queued=pendingPeerIce; pendingPeerIce=[];
  for(const c of queued){try{await pc.addIceCandidate(c)}catch{}}
}
async function addCallCandidate(candidate){
  if(!callPc||!callPc.remoteDescription){pendingCallIce.push(candidate);return}
  try{await callPc.addIceCandidate(candidate)}catch{}
}
async function flushCallIce(){
  const queued=pendingCallIce; pendingCallIce=[];
  for(const c of queued){try{await callPc.addIceCandidate(c)}catch{}}
}
function newPeer(name){
  pc=new RTCPeerConnection(rtcConfig);
  pc.onicecandidate=e=>{if(e.candidate)sendEnvelope(name,'signal',{kind:'signal',signal:{candidate:e.candidate}})};
  pc.onconnectionstatechange=()=>$('p2pStatus').textContent='P2P: '+pc.connectionState;
  pc.ondatachannel=e=>setupChannel(e.channel,name);
  return pc;
}
function setupChannel(channel,name){
  dc=channel;
  dc.onopen=()=>$('p2pStatus').textContent='P2P connected — messages go device-to-device (still encrypted)';
  dc.onclose=()=>$('p2pStatus').textContent='P2P closed — relay mode';
  dc.onmessage=async e=>{const env=JSON.parse(e.data);await handleObject(name,await decryptFrom(name,env),null)};
}
async function handleSignal(from,signal){
  if(!pc||pc.connectionState==='closed'){await loadIceConfig();newPeer(from)}
  if(signal.sdp){
    await pc.setRemoteDescription(signal.sdp);
    if(signal.sdp.type==='offer'){
      const ans=await pc.createAnswer(); await pc.setLocalDescription(ans);
      await sendEnvelope(from,'signal',{kind:'signal',signal:{sdp:pc.localDescription}});
    }
    await flushPeerIce();
  }else if(signal.candidate){await addPeerCandidate(signal.candidate)}
}
// ---- Audio/video calls over WebRTC (encrypted signaling, media peer-to-peer)
let callPeer=null, callVideo=false, callTimerInt=null, callStartedAt=null, pendingOffer=null, facingMode='user';
let ringInt=null, ringCtx=null, incomingTimeout=null, callAudioUnlocked=false;
let pendingCallAction=new URLSearchParams(location.search).get('call')||'';
function unlockCallAudio(){
  try{
    if(!ringCtx) ringCtx=new (window.AudioContext||window.webkitAudioContext)();
    if(ringCtx.state==='suspended') ringCtx.resume().catch(()=>{});
    callAudioUnlocked=true;
  }catch{}
}
function startRinging(){
  stopRinging();
  const buzz=()=>{if(navigator.vibrate)navigator.vibrate([500,220,500,220,500])};
  buzz();
  try{
    if(!ringCtx) ringCtx=new (window.AudioContext||window.webkitAudioContext)();
    if(ringCtx.state==='suspended') ringCtx.resume().catch(()=>{});
    const tone=()=>{
      if(!ringCtx)return;
      if(ringCtx.state==='suspended') ringCtx.resume().catch(()=>{});
      // Two-tone ring, closer to a phone than a single beep.
      [[0,440],[0,480],[0.42,440],[0.42,480]].forEach(([off,freq])=>{
        const o=ringCtx.createOscillator(),g=ringCtx.createGain();
        o.type='sine'; o.frequency.value=freq;
        g.gain.setValueAtTime(0.0001,ringCtx.currentTime+off);
        g.gain.exponentialRampToValueAtTime(0.16,ringCtx.currentTime+off+0.03);
        g.gain.exponentialRampToValueAtTime(0.0001,ringCtx.currentTime+off+0.32);
        o.connect(g).connect(ringCtx.destination);
        o.start(ringCtx.currentTime+off); o.stop(ringCtx.currentTime+off+0.34);
      });
    };
    tone(); ringInt=setInterval(()=>{tone();buzz()},2400);
  }catch{ringInt=setInterval(buzz,2400)}
}
function stopRinging(){
  clearInterval(ringInt); ringInt=null;
  if(navigator.vibrate)navigator.vibrate(0);
}
function clearIncomingTimeout(){
  clearTimeout(incomingTimeout); incomingTimeout=null;
}
async function closeCallNotification(){
  try{
    const reg=await navigator.serviceWorker?.ready;
    const notes=await reg?.getNotifications?.({tag:'incoming-call'})||[];
    notes.forEach(n=>n.close());
  }catch{}
}
async function alertIncomingCall(from){
  if(!document.hidden) return;
  try{
    if(!('Notification' in window) || Notification.permission!=='granted') return;
    const reg=await navigator.serviceWorker.ready;
    await reg.showNotification('Incoming call',{
      body:`@${from} is calling`,
      icon:'/icon.svg', badge:'/icon.svg',
      tag:'incoming-call', renotify:true, requireInteraction:true,
      vibrate:[500,220,500,220,500],
      data:{url:'/?incoming=1', kind:'call'},
      actions:[{action:'decline',title:'Decline'},{action:'accept',title:'Accept'}]
    });
  }catch{}
}
function callerLabel(name){
  const display=contacts[name]?.profile?.displayName;
  return display&&display!==name?display:'@'+name;
}
function resumeIncomingCall(){
  if(!pendingOffer) return;
  const {from,signal}=pendingOffer;
  showCallView(from, signal.video?'Video call':'Voice call', !!signal.video);
  $('callName').textContent=callerLabel(from);
  $('callControls').classList.add('hidden');
  $('incomingActions').classList.remove('hidden');
  startRinging();
  closeCallNotification();
}
async function applyCallAction(){
  if(!pendingCallAction||!pendingOffer) return;
  const action=pendingCallAction; pendingCallAction='';
  if(action==='decline') endCall(true);
  else if(action==='accept'){
    try{await acceptCall()}catch{}
  }
}
function showCallView(name,status,video){
  callPeer=name; callVideo=!!video;
  const view=$('callView');
  document.body.classList.add('call-open');
  view.classList.remove('hidden','connected','video-on');
  view.classList.toggle('audio-only',!video);
  $('callAvatar').textContent=contacts[name]?.profile?.avatar||'💬';
  $('callName').textContent=callerLabel(name);
  setCallStatus(status, video);
  $('callTimer').classList.add('hidden');
  $('incomingActions').classList.add('hidden');
  $('callControls').classList.remove('hidden');
  $('muteBtn').classList.remove('off'); $('cameraBtn').classList.remove('off');
  $('cameraAction').style.display=video?'':'none';
  $('flipAction').style.display=video?'':'none';
  setIcon($('muteIcon'),'call-mic');
  setIcon($('cameraIcon'),'call-video');
  $('muteLabel').textContent='Mute';
}
function callConnected(){
  $('callView').classList.add('connected');
  if(callVideo)$('callView').classList.add('video-on');
  setCallStatus('Connected · encrypted');
  if(callStartedAt)return;
  callStartedAt=Date.now();
  $('callTimer').classList.remove('hidden');
  callTimerInt=setInterval(()=>{
    const s=Math.floor((Date.now()-callStartedAt)/1000);
    $('callTimer').textContent=String(Math.floor(s/60)).padStart(2,'0')+':'+String(s%60).padStart(2,'0');
  },500);
}
function wireCallPc(name){
  callPc=new RTCPeerConnection(rtcConfig);
  localStream.getTracks().forEach(tr=>callPc.addTrack(tr,localStream));
  callPc.ontrack=e=>{
    $('remoteVideo').srcObject=e.streams[0];
    if(e.track.kind==='video')$('callView').classList.add('video-on');
    callConnected();
  };
  callPc.onconnectionstatechange=()=>{
    if(callPc?.connectionState==='connected')callConnected();
    if(['failed','disconnected'].includes(callPc?.connectionState))
      setCallStatus('Connection lost…');
  };
  callPc.onicecandidate=e=>{if(e.candidate)sendEnvelope(name,'signal',{kind:'call-signal',signal:{candidate:e.candidate}})};
}
async function startCall(video){
  if(!current||current.kind!=='contact')return;
  const name=current.id;
  pendingCallIce=[];
  await loadIceConfig();
  showCallView(name,video?'Starting video call…':'Calling…',video);
  try{
    localStream=await navigator.mediaDevices.getUserMedia({audio:true,video:video?{facingMode}:false});
  }catch(e){endCall(false);throw e}
  $('localVideo').srcObject=localStream;
  wireCallPc(name);
  const offer=await callPc.createOffer({offerToReceiveAudio:true,offerToReceiveVideo:!!video});
  await callPc.setLocalDescription(offer);
  await sendEnvelope(name,'signal',{kind:'call-signal',signal:{sdp:callPc.localDescription,video}});
  setCallStatus('Calling @'+name+'…', video);
  $('p2pStatus').textContent='Calling '+name+'…';
}
async function handleCallSignal(from,signal){
  if(signal.hangup){endCall(false);return}
  if(signal.sdp&&signal.sdp.type==='offer'){
    if(pendingOffer||callPc){
      sendEnvelope(from,'signal',{kind:'call-signal',signal:{hangup:true}}).catch(()=>{});
      return;
    }
    pendingOffer={from,signal};
    showCallView(from, signal.video?'Video call':'Voice call', !!signal.video);
    $('callName').textContent=callerLabel(from);
    $('callControls').classList.add('hidden');
    $('incomingActions').classList.remove('hidden');
    if(!contacts[from]){try{const c=await ensureContact(from);
      $('callAvatar').textContent=c.profile?.avatar||'💬';
      $('callName').textContent=callerLabel(from)}catch{}}
    startRinging();
    alertIncomingCall(from);
    clearIncomingTimeout();
    incomingTimeout=setTimeout(()=>{
      if(!pendingOffer)return;
      const missedFrom=pendingOffer.from, missedVideo=!!pendingOffer.signal?.video;
      endCall(true);
      const chat=contacts[missedFrom];
      if(chat) addMessage(chat,{kind:'text',id:crypto.randomUUID(),ts:Date.now(),from:missedFrom,
        text:missedVideo?'Missed video call':'Missed voice call'});
    },45000);
    applyCallAction();
  }else if(signal.sdp&&callPc){
    await callPc.setRemoteDescription(signal.sdp);
    await flushCallIce();
    setCallStatus('Connecting…');
  }else if(signal.candidate){
    await addCallCandidate(signal.candidate);
  }
}
async function acceptCall(){
  if(!pendingOffer)return;
  const {from,signal}=pendingOffer; pendingOffer=null; stopRinging(); clearIncomingTimeout(); closeCallNotification();
  $('incomingActions').classList.add('hidden');
  $('callControls').classList.remove('hidden');
  setCallStatus('Connecting…');
  try{
    localStream=await navigator.mediaDevices.getUserMedia(
      {audio:true,video:signal.video?{facingMode}:false});
  }catch(e){endCall(true);alert(e.message);return}
  $('localVideo').srcObject=localStream;
  await loadIceConfig();
  wireCallPc(from);
  await callPc.setRemoteDescription(signal.sdp);
  await flushCallIce();
  const ans=await callPc.createAnswer(); await callPc.setLocalDescription(ans);
  await sendEnvelope(from,'signal',{kind:'call-signal',signal:{sdp:callPc.localDescription}});
}
function endCall(notify=true){
  stopRinging(); clearIncomingTimeout(); closeCallNotification();
  const peer=callPeer||pendingOffer?.from||current?.id;
  if(notify&&peer)sendEnvelope(peer,'signal',{kind:'call-signal',signal:{hangup:true}}).catch(()=>{});
  pendingOffer=null; callPeer=null; callStartedAt=null; pendingCallIce=[];
  clearInterval(callTimerInt); callTimerInt=null;
  localStream?.getTracks().forEach(tr=>tr.stop()); localStream=null;
  callPc?.close(); callPc=null;
  $('remoteVideo').srcObject=null; $('localVideo').srcObject=null;
  $('callView').classList.add('hidden');
  $('callView').classList.remove('connected','video-on','audio-only');
  document.body.classList.remove('call-open');
}
// ---- UI events
// ---- Full login page: sign in / create account
function authError(msg){
  const e=$('authError'); e.textContent=msg; e.classList.remove('hidden');
  const card=document.querySelector('.authCard'); card.classList.remove('shake'); void card.offsetWidth; card.classList.add('shake');
}
function authNotice(msg){const n=$('authNotice');n.textContent=msg;n.classList.remove('hidden')}
let serverNeedsFirstAccount=false;
async function refreshServerInfo(){
  try{
    localStorage.setItem('server',$('server').value.trim());
    const r=await api('/api/server-info');
    serverNeedsFirstAccount=!!r.needsFirstAccount;
  }catch{serverNeedsFirstAccount=false}
  if(serverNeedsFirstAccount){
    $('inviteLegend').textContent='Set up this server';
    $('inviteIntro').textContent='This is a brand-new server with no accounts yet, so no invite code is needed. The first account you create becomes the admin and can invite everyone else.';
    $('inviteHint').textContent='Leave the invite code blank and tap Next.';
  }else{
    $('inviteLegend').textContent='Enter your invite code';
    $('inviteIntro').textContent='ɨռȶɛʀчат is invite-only. Ask someone who already has an account for a code.';
    $('inviteHint').textContent='Codes look like INTER-XXXX-XXXX and work once.';
  }
  return serverNeedsFirstAccount;
}
function showTab(create){
  if(create)refreshServerInfo();
  $('tabCreate').classList.toggle('active',create);
  $('tabSignIn').classList.toggle('active',!create);
  $('createForm').classList.toggle('hidden',!create);
  $('signInForm').classList.toggle('hidden',create);
  $('authError').classList.add('hidden');
}
$('tabSignIn').onclick=()=>showTab(false);
$('tabCreate').onclick=()=>showTab(true);
document.querySelectorAll('.togglePass').forEach(b=>b.onclick=()=>{
  const input=$(b.dataset.target);
  input.type=input.type==='password'?'text':'password';
  b.textContent=input.type==='password'?'Show':'Hide';
});
$('loginPassphrase').addEventListener('keyup',e=>
  $('capsWarning').classList.toggle('hidden',!e.getModifierState?.('CapsLock')));
$('forgotBtn').onclick=()=>$('forgotPanel').classList.toggle('hidden');
$('avatar').onchange=()=>$('avatarPreview').textContent=$('avatar').value;
function strength(pass){
  let s=0; if(pass.length>=8)s++; if(pass.length>=12)s++;
  if(/[a-z]/.test(pass)&&/[A-Z]/.test(pass))s++;
  if(/\d/.test(pass))s++; if(/[^A-Za-z0-9]/.test(pass))s++;
  return s;
}
$('newPassphrase').addEventListener('input',()=>{
  const s=strength($('newPassphrase').value);
  const labels=['Too weak','Weak','Okay','Good','Strong','Excellent'];
  $('strengthBar').style.width=(s*20)+'%';
  $('strengthBar').style.background=['#b3261e','#b3261e','#e8a13a','#e8a13a','#00a884','#00a884'][s];
  $('strengthText').textContent=$('newPassphrase').value?labels[s]+' — a long passphrase of several words is best':'';
});
let usernameTimer=null;
$('newUsername').addEventListener('input',()=>{
  clearTimeout(usernameTimer);
  const name=$('newUsername').value.trim().toLowerCase();
  if(!/^[a-z0-9_.-]{3,32}$/.test(name)){$('usernameHint').textContent='3–32 characters: letters, numbers, _ . -';return}
  $('usernameHint').textContent='Checking availability…';
  usernameTimer=setTimeout(async()=>{
    try{await api('/api/users/'+encodeURIComponent(name));$('usernameHint').textContent='❌ '+name+' is already taken on this server'}
    catch{$('usernameHint').textContent='✅ '+name+' is available'}
  },400);
});
async function finishLogin(inviteCode){
  const r=await api('/api/register',{method:'POST',body:JSON.stringify(
    {username:me.username,publicKey:me.publicJwk,token:me.token,profile:me.profile,inviteCode})});
  me.token=r.token; me.role=r.role||me.role||'member';
  if(r.invitedBy) me.invitedBy=r.invitedBy;
  if($('rememberMe').checked){
    localStorage.setItem('loginHint',me.username);
    await saveSession();
  }else{
    localStorage.removeItem('loginHint');
    await clearSession();
  }
  save(); await start();
}
$('signInForm').onsubmit=async e=>{
  e.preventDefault(); $('authError').classList.add('hidden');
  const btn=$('signInBtn'); btn.disabled=true; btn.textContent='Unlocking…';
  try{
    localStorage.setItem('server',$('server').value.trim());
    if(!localStorage.getItem('vault'))
      throw new Error('No account on this device yet. Create an account, or import your encrypted backup first.');
    await unlockVault($('loginPassphrase').value);
    const entered=$('loginUsername').value.trim().toLowerCase();
    if(entered&&entered!==me.username)
      throw new Error('This device holds the account "'+me.username+'", not "'+entered+'".');
    await finishLogin();
  }catch(err){
    authError(err.message.includes('operation-specific')?'Wrong passphrase. Check Caps Lock and try again.':err.message);
  }finally{btn.disabled=false;btn.textContent='Sign in & unlock'}
};
$('checkInvite').onclick=async()=>{
  const code=$('inviteCode').value.trim().toUpperCase();
  if(!code){
    if(await refreshServerInfo())return;
    $('inviteHint').textContent='Enter the code someone with an account gave you.';return;
  }
  try{
    localStorage.setItem('server',$('server').value.trim());
    const r=await api('/api/invites/validate',{method:'POST',body:JSON.stringify({code})});
    $('inviteHint').textContent='✅ Valid code — invited by @'+r.invitedBy+', expires '+new Date(r.expiresAt).toLocaleDateString()+'.';
  }catch(err){$('inviteHint').textContent='❌ '+err.message}
};

// Signup wizard: Invite ➜ Profile ➜ Passphrase ➜ Done
let signupStep=1;
function showStep(n){
  signupStep=Math.min(4,Math.max(1,n));
  document.querySelectorAll('.signupStep').forEach(f=>
    f.classList.toggle('hidden',Number(f.dataset.step)!==signupStep));
  document.querySelectorAll('.stepTab').forEach(tab=>{
    const s=Number(tab.dataset.step);
    tab.classList.toggle('active',s===signupStep);
    tab.classList.toggle('done',s<signupStep);
    tab.querySelector('.stepNum').textContent=s<signupStep?'✓':s;
  });
  $('stepBack').classList.toggle('hidden',signupStep===1);
  $('stepNext').classList.toggle('hidden',signupStep===4);
  $('stepCount').textContent='Step '+signupStep+' of 4';
  $('authError').classList.add('hidden');
  if(signupStep===4){
    $('reviewBox').innerHTML='';
    const rows=[
      ['Invite code',$('inviteCode').value.trim().toUpperCase()||'None — first account (admin)'],
      ['Display name',($('avatar').value+' '+($('displayName').value.trim()||$('newUsername').value.trim()))],
      ['Username','@'+$('newUsername').value.trim().toLowerCase()],
      ['Passphrase','•••••••• ('+$('newPassphrase').value.length+' characters)'],
    ];
    rows.forEach(([k,v])=>{
      const d=document.createElement('div');
      const b=document.createElement('b'); b.textContent=k;
      d.append(b,document.createTextNode(v)); $('reviewBox').append(d);
    });
  }
}
async function validateStep(n){
  if(n===1){
    const code=$('inviteCode').value.trim().toUpperCase();
    localStorage.setItem('server',$('server').value.trim());
    if(!code){
      if(await refreshServerInfo())return true;
      throw new Error('Enter your invite code');
    }
    const r=await api('/api/invites/validate',{method:'POST',body:JSON.stringify({code})});
    $('inviteHint').textContent='✅ Valid code — invited by @'+r.invitedBy+'.';
    return true;
  }
  if(n===2){
    const name=$('newUsername').value.trim().toLowerCase();
    if(!/^[a-z0-9_.-]{3,32}$/.test(name))throw new Error('Username must be 3–32 characters: letters, numbers, _ . -');
    try{await api('/api/users/'+encodeURIComponent(name));throw new Error('@'+name+' is already taken on this server')}
    catch(e){if(e.message.includes('already taken'))throw e;/* 404 = available */}
    return true;
  }
  if(n===3){
    if($('newPassphrase').value.length<8)throw new Error('Passphrase must be at least 8 characters');
    if($('newPassphrase').value!==$('confirmPassphrase').value)throw new Error('Passphrases do not match');
    if(!$('understand').checked)throw new Error('Please tick the box confirming you understand passphrase recovery');
    return true;
  }
  return true;
}
$('stepNext').onclick=async()=>{
  const btn=$('stepNext'); btn.disabled=true; btn.textContent='Checking…';
  try{await validateStep(signupStep);showStep(signupStep+1)}
  catch(e){authError(e.message)}
  finally{btn.disabled=false;btn.textContent='Next →'}
};
$('stepBack').onclick=()=>showStep(signupStep-1);
document.querySelectorAll('.stepTab').forEach(tab=>tab.onclick=async()=>{
  const target=Number(tab.dataset.step);
  if(target<signupStep){showStep(target);return}
  try{for(let s=signupStep;s<target;s++)await validateStep(s);showStep(target)}
  catch(e){authError(e.message)}
});
showStep(1);

$('createForm').onsubmit=async e=>{
  e.preventDefault(); $('authError').classList.add('hidden');
  const btn=$('createBtn'); btn.disabled=true; btn.textContent='Creating your keys…';
  try{
    const username=$('newUsername').value.trim().toLowerCase();
    const passphrase=$('newPassphrase').value;
    if(!/^[a-z0-9_.-]{3,32}$/.test(username))throw new Error('Username must be 3–32 characters: letters, numbers, _ . -');
    if(passphrase.length<8)throw new Error('Passphrase must be at least 8 characters');
    if(passphrase!==$('confirmPassphrase').value)throw new Error('Passphrases do not match');
    if(!$('understand').checked)throw new Error('Please tick the box confirming you understand passphrase recovery');
    const inviteCode=$('inviteCode').value.trim().toUpperCase();
    if(!inviteCode&&!(await refreshServerInfo()))
      throw new Error('An invite code from an existing member is required');
    if(localStorage.getItem('vault')&&!confirm('This device already has an account. Creating a new one replaces it here (export a backup first if you need it). Continue?'))
      throw new Error('Cancelled');
    localStorage.setItem('server',$('server').value.trim());
    const pair=await crypto.subtle.generateKey({name:'ECDH',namedCurve:'P-256'},true,['deriveKey']);
    me={username,token:null,
        profile:{displayName:$('displayName').value.trim()||username,avatar:$('avatar').value},
        privateJwk:await crypto.subtle.exportKey('jwk',pair.privateKey),
        publicJwk:await crypto.subtle.exportKey('jwk',pair.publicKey)};
    contacts={}; groups={}; blocked=new Set(); inviteLinked=new Set();
    await createVault(passphrase);
    await finishLogin(inviteCode);
  }catch(err){authError(err.message)}
  finally{btn.disabled=false;btn.textContent='Create account'}
};
$('exportVault').onclick=()=>{
  const v=localStorage.getItem('vault'); if(!v)return alert('No backup yet — create/unlock first');
  const a=document.createElement('a');
  a.href=URL.createObjectURL(new Blob([v],{type:'application/json'}));
  a.download='interchat-encrypted-backup.json'; a.click();
};
$('importVault').onchange=async e=>{
  const f=e.target.files[0]; if(!f)return;
  await clearSession(); // a saved session belongs to the old vault
  localStorage.setItem('vault',await f.text());
  authNotice('Backup imported. Now sign in with its passphrase.');showTab(false);
};
$('lock').onclick=async()=>{await clearSession();location.reload()};
function showComposeHint(message){
  const hint=$('composeHint');
  hint.textContent=message||'';
  hint.classList.toggle('hidden',!message);
}
function renderComposeContacts(){
  const box=$('composeContacts'); if(!box)return;
  const q=($('contactName').value||'').trim().toLowerCase().replace(/^@/,'');
  const names=Object.keys(contacts).filter(n=>!q||n.includes(q)||(contacts[n].profile?.displayName||'').toLowerCase().includes(q))
    .sort((a,b)=>chatTitle('contact',a).localeCompare(chatTitle('contact',b),undefined,{sensitivity:'base'}));
  box.innerHTML='';
  names.slice(0,6).forEach(name=>{
    const c=contacts[name];
    const b=document.createElement('button');
    b.type='button';
    b.className='composePick';
    b.innerHTML=`<span class="avatar">${c.profile?.avatar||'💬'}</span><span><strong></strong><span></span></span>`;
    b.querySelector('strong').textContent=chatTitle('contact',name);
    b.querySelector('span span').textContent='@'+name+(c.online?' · Online':'');
    b.onclick=async()=>{closeCompose(); await select({kind:'contact',id:name})};
    box.append(b);
  });
}
$('composeChatForm').onsubmit=async e=>{
  e.preventDefault();
  showComposeHint('');
  try{
    const n=$('contactName').value.trim().toLowerCase().replace(/^@/,'');
    if(!n)throw new Error('Enter a username');
    if(n===me.username)throw new Error('That is you');
    await ensureContact(n); closeCompose(); await select({kind:'contact',id:n});
  }catch(err){showComposeHint(err.message)}
};
$('contactName').addEventListener('input',()=>{
  const el=$('contactName');
  const next=el.value.toLowerCase().replace(/^@+/,'');
  if(el.value!==next) el.value=next;
  showComposeHint('');
  renderComposeContacts();
});
$('createGroup').onclick=async()=>{
  showComposeHint('');
  try{
    const name=$('groupName').value.trim(); if(!name)throw new Error('Group name required');
    const members=[...new Set($('groupMembers').value.split(',').map(s=>s.trim().toLowerCase().replace(/^@/,'')).filter(Boolean))];
    if(!members.length)throw new Error('Add at least one member username');
    for(const m of members)await ensureContact(m);
    const key=await crypto.subtle.generateKey({name:'AES-GCM',length:256},true,['encrypt','decrypt']);
    const keyB64=b64(await crypto.subtle.exportKey('raw',key));
    const id=crypto.randomUUID();
    groups[id]={name,members:[me.username,...members],keyB64,messages:[]}; save(); renderContacts(); closeCompose();
    // Group key is sent to each member inside their pairwise encrypted channel.
    for(const m of members)
      await sendEnvelope(m,'message',{kind:'group-invite',groupId:id,name,members:groups[id].members,groupKey:keyB64});
    await select({kind:'group',id});
  }catch(e){showComposeHint(e.message)}
};
$('send').onclick=async()=>{
  const text=$('text').value.trim(); if(!text||!current)return; $('text').value='';
  try{await sendChatObject({kind:'text',text})}catch(e){alert('Send failed: '+e.message)}
};
$('text').addEventListener('keydown',e=>{if(e.key==='Enter')$('send').click()});
$('text').addEventListener('input',()=>{
  if(current?.kind==='contact'&&Date.now()-lastTyping>3000){
    lastTyping=Date.now();
    sendEnvelope(current.id,'signal',{kind:'typing'}).catch(()=>{});
  }
});
$('search').addEventListener('input',renderMessages);
$('chatSearch').addEventListener('input',renderContacts);
$('backBtn').onclick=()=>{document.body.classList.remove('chat-open');setBottomNav('chats');syncFab();renderContacts()};
$('actionClose').onclick=closeActionSheet;
$('actionSheet').addEventListener('click',e=>{if(e.target.id==='actionSheet')closeActionSheet()});
$('deleteChatBtn').onclick=()=>{
  document.querySelector('.menu').open=false;
  if(current) deleteChat(current.kind, current.id);
};
$('blockBtn').onclick=()=>{
  if(!current||current.kind!=='contact')return;
  blocked.has(current.id)?blocked.delete(current.id):blocked.add(current.id);
  save(); renderContacts(); select(current);
};
$('connectP2P').onclick=async()=>{
  if(!current||current.kind!=='contact')return;
  newPeer(current.id); setupChannel(pc.createDataChannel('chat'),current.id);
  const offer=await pc.createOffer(); await pc.setLocalDescription(offer);
  await sendEnvelope(current.id,'signal',{kind:'signal',signal:{sdp:pc.localDescription}});
  $('p2pStatus').textContent='P2P invitation sent…';
};
$('audioCall').onclick=()=>startCall(false).catch(e=>alert(e.message));
$('videoCall').onclick=()=>startCall(true).catch(e=>alert(e.message));
$('hangup').onclick=()=>endCall(true);
$('acceptCall').onclick=()=>acceptCall();
$('declineCall').onclick=()=>endCall(true);
$('muteBtn').onclick=()=>{
  const track=localStream?.getAudioTracks()[0]; if(!track)return;
  track.enabled=!track.enabled;
  $('muteBtn').classList.toggle('off',!track.enabled);
  setIcon($('muteIcon'), track.enabled?'call-mic':'call-mic-off');
  $('muteLabel').textContent=track.enabled?'Mute':'Unmute';
};
$('cameraBtn').onclick=()=>{
  const track=localStream?.getVideoTracks()[0]; if(!track)return;
  track.enabled=!track.enabled;
  $('cameraBtn').classList.toggle('off',!track.enabled);
  setIcon($('cameraIcon'), track.enabled?'call-video':'call-video-off');
  $('localVideo').style.display=track.enabled?'':'none';
};
$('flipBtn').onclick=async()=>{
  if(!callPc||!localStream)return;
  facingMode=facingMode==='user'?'environment':'user';
  try{
    const stream=await navigator.mediaDevices.getUserMedia({video:{facingMode}});
    const newTrack=stream.getVideoTracks()[0];
    const sender=callPc.getSenders().find(s=>s.track?.kind==='video');
    if(sender)await sender.replaceTrack(newTrack);
    localStream.getVideoTracks().forEach(tr=>{tr.stop();localStream.removeTrack(tr)});
    localStream.addTrack(newTrack);
    $('localVideo').srcObject=localStream;
  }catch(e){alert('Could not flip camera: '+e.message)}
};
async function sendFile(file,text=''){
  if(file.size>2_000_000)throw new Error('File too large for prototype (max ~2 MB)');
  const dataUrl=await new Promise((res,rej)=>{const r=new FileReader();r.onload=()=>res(r.result);r.onerror=rej;r.readAsDataURL(file)});
  await sendChatObject({kind:'file',fileName:file.name,mime:file.type||'application/octet-stream',dataUrl,text});
}
function openPhotoViewer(src){
  $('photoViewerImg').src=src;
  $('photoViewer').classList.remove('hidden');
}
function closePhotoViewer(){$('photoViewer').classList.add('hidden'); $('photoViewerImg').src=''}
async function compressImage(file){
  if(file.type==='image/gif'&&file.size<=1_500_000) return file;
  const bitmap=await createImageBitmap(file);
  const max=1600;
  const scale=Math.min(1, max/Math.max(bitmap.width, bitmap.height));
  const canvas=document.createElement('canvas');
  canvas.width=Math.max(1, Math.round(bitmap.width*scale));
  canvas.height=Math.max(1, Math.round(bitmap.height*scale));
  canvas.getContext('2d').drawImage(bitmap,0,0,canvas.width,canvas.height);
  bitmap.close?.();
  let quality=0.84, blob=null;
  do{
    blob=await new Promise(resolve=>canvas.toBlob(resolve,'image/jpeg',quality));
    quality-=0.1;
  }while(blob&&blob.size>900_000&&quality>=0.5);
  if(!blob||blob.size>1_500_000) throw new Error('Photo is too large to send');
  const base=(file.name||'photo').replace(/\.[^.]+$/,'')||'photo';
  return new File([blob], base+'.jpg', {type:'image/jpeg'});
}
let pendingPhotos=[];
function closePhotoSheet(){
  pendingPhotos=[];
  $('photoSheet').classList.add('hidden');
  $('photoPreview').src='';
  $('photoCaption').value='';
  $('photoHint').textContent='';
}
async function queuePhotos(files){
  pendingPhotos=[...files];
  if(!pendingPhotos.length)return;
  $('photoSheetTitle').textContent=pendingPhotos.length>1?('Send '+pendingPhotos.length+' photos'):'Send photo';
  $('photoSend').textContent=pendingPhotos.length>1?'Send photos':'Send photo';
  $('photoHint').textContent='Preparing photo…';
  $('photoSheet').classList.remove('hidden');
  try{
    const ready=await compressImage(pendingPhotos[0]);
    pendingPhotos[0]=ready;
    $('photoPreview').src=URL.createObjectURL(ready);
    $('photoHint').textContent=pendingPhotos.length>1?'The caption is added to the first photo.':'Photos are resized before sending.';
  }catch(err){
    $('photoHint').textContent=err.message||'Could not read that photo';
  }
}
$('fileInput').onchange=async e=>{
  const files=[...e.target.files];
  e.target.value='';
  if(!files.length)return;
  const images=files.filter(file=>file.type.startsWith('image/'));
  const others=files.filter(file=>!file.type.startsWith('image/'));
  try{
    if(images.length) await queuePhotos(images);
    for(const file of others) await sendFile(file);
  }catch(err){alert(err.message)}
};
$('photoCancel').onclick=closePhotoSheet;
$('photoSheet').addEventListener('click',e=>{if(e.target.id==='photoSheet')closePhotoSheet()});
$('photoSend').onclick=async()=>{
  const btn=$('photoSend');
  btn.disabled=true;
  try{
    const caption=$('photoCaption').value.trim();
    for(let i=0;i<pendingPhotos.length;i++){
      $('photoHint').textContent='Sending '+(i+1)+' of '+pendingPhotos.length+'…';
      const photo=i===0?pendingPhotos[i]:await compressImage(pendingPhotos[i]);
      await sendFile(photo, i===0?caption:'');
    }
    closePhotoSheet();
  }catch(err){$('photoHint').textContent=err.message}
  finally{btn.disabled=false}
};
$('photoViewerClose').onclick=closePhotoViewer;
$('photoViewer').onclick=e=>{if(e.target.id==='photoViewer'||e.target.id==='photoViewerImg')closePhotoViewer()};
$('record').onclick=async()=>{
  try{
    if(recorder?.state==='recording'){recorder.stop();setIcon($('record'),'mic');return}
    const stream=await navigator.mediaDevices.getUserMedia({audio:true});
    recorder=new MediaRecorder(stream); recordChunks=[];
    recorder.ondataavailable=e=>recordChunks.push(e.data);
    recorder.onstop=async()=>{
      stream.getTracks().forEach(t=>t.stop());
      const blob=new Blob(recordChunks,{type:recorder.mimeType||'audio/webm'});
      await sendFile(new File([blob],'voice-note.webm',{type:blob.type}));
    };
    recorder.start(); setIcon($('record'),'stop');
  }catch(e){alert(e.message)}
};
function inviteDate(ts){
  return ts?new Date(ts).toLocaleDateString([], {month:'short',day:'numeric'}):'';
}
async function loadInvites(){
  try{
    const {invites}=await api('/api/invites');
    const box=$('myInvites'); box.innerHTML='';
    if(!invites.length){
      box.innerHTML='<p class="inviteEmpty">No invite codes yet. Create one to add someone.</p>';
      return;
    }
    const groups=[
      ['Active', invites.filter(i=>i.status==='active')],
      ['Used', invites.filter(i=>i.status==='used')],
      ['Closed', invites.filter(i=>i.status==='expired'||i.status==='revoked')],
    ];
    groups.forEach(([title, items])=>{
      if(!items.length) return;
      const section=document.createElement('section'); section.className='inviteGroup';
      const head=document.createElement('h2'); head.textContent=title;
      section.append(head);
      items.slice().reverse().forEach(i=>{
        const row=document.createElement('div'); row.className='inviteRow';
        const text=document.createElement('div');
        const titleEl=document.createElement('strong');
        const meta=document.createElement('span');
        if(i.status==='used'){
          titleEl.textContent='@'+(i.usedBy||'someone');
          meta.textContent='Joined with your invite';
        }else if(i.status==='active'){
          titleEl.textContent='Ready to share';
          meta.textContent='Expires '+inviteDate(i.expiresAt);
        }else{
          titleEl.textContent=i.status==='revoked'?'Revoked':'Expired';
          meta.textContent=i.expiresAt?'Was valid until '+inviteDate(i.expiresAt):'No longer usable';
        }
        text.append(titleEl, meta);
        const badge=document.createElement('span');
        badge.className='inviteBadge '+i.status;
        badge.textContent=i.status;
        row.append(text, badge);
        if(i.status==='active'){
          const b=document.createElement('button'); b.className='ghost'; b.type='button'; b.textContent='Revoke';
          b.onclick=async()=>{await api('/api/invites/revoke',{method:'POST',body:JSON.stringify({id:i.id})});loadInvites()};
          row.append(b);
        }
        section.append(row);
      });
      box.append(section);
    });
  }catch{}
}
$('makeInvite').onclick=async()=>{
  try{
    const r=await api('/api/invites',{method:'POST',body:'{}'});
    $('newInvite').classList.remove('hidden');
    $('inviteCodeOut').textContent=r.code;
    $('copyInvite').textContent='Copy code';
    loadInvites();
  }catch(e){alert(e.message)}
};
async function copyInviteCode(){
  const code=$('inviteCodeOut').textContent.trim();
  if(!code)return;
  try{await navigator.clipboard.writeText(code);$('copyInvite').textContent='Copied'}
  catch{
    const tmp=document.createElement('textarea'); tmp.value=code; document.body.append(tmp); tmp.select(); document.execCommand('copy'); tmp.remove();
    $('copyInvite').textContent='Copied';
  }
}
$('copyInvite').onclick=copyInviteCode;
$('shareInvite').onclick=async()=>{
  const code=$('inviteCodeOut').textContent.trim();
  if(!code)return;
  if(navigator.share){
    try{await navigator.share({title:'Interchat invite', text:'Join me on Interchat with invite code '+code}); return}
    catch{}
  }
  copyInviteCode();
};

// ---- Admin dashboard ----
let adminUsersCache=[];
async function loadDashboard(){
  const [overview,users,invites]=await Promise.all([
    api('/api/admin/overview'),api('/api/admin/users'),api('/api/admin/invites')]);
  adminUsersCache=users.users;
  const stats=[
    [overview.users,'Total users'],[overview.online,'Online now'],
    [overview.admins,'Admins'],[overview.disabled,'Disabled'],
    [overview.invitesActive,'Active invites'],[overview.invitesUsed,'Invites used'],
    [overview.queuedMessages,'Queued encrypted msgs'],
    [Math.floor(overview.uptimeSeconds/60)+'m','Server uptime'],
  ];
  $('statCards').innerHTML='';
  stats.forEach(([num,label])=>{
    const d=document.createElement('div'); d.className='statCard';
    d.innerHTML='<div class="num"></div><div class="label"></div>';
    d.querySelector('.num').textContent=num;
    d.querySelector('.label').textContent=label;
    $('statCards').append(d);
  });
  const tbody=$('adminUsers'); tbody.innerHTML='';
  const cards=$('adminUserCards'); cards.innerHTML='';
  const q=($('adminUserSearch').value||'').trim().toLowerCase().replace(/^@/,'');
  users.users.filter(u=>!q||u.username.includes(q)).forEach(u=>{
    const tr=document.createElement('tr');
    const cells=[
      `${u.profile?.avatar||'💬'} @${u.username}${u.profile?.displayName&&u.profile.displayName!==u.username?' · '+u.profile.displayName:''}`,
      '',u.disabled?'🚫 Disabled':(u.online?'🟢 Online':'⚪ Offline'),
      u.invitedBy?'@'+u.invitedBy:'—',
      u.createdAt?new Date(u.createdAt).toLocaleDateString():'—',''];
    cells.forEach((c,i)=>{
      const td=document.createElement('td');
      if(i===1){const b=document.createElement('span');b.className='roleBadge'+(u.role==='admin'?' admin':'');b.textContent=u.role;td.append(b)}
      else td.textContent=c;
      tr.append(td);
    });
    const actions=tr.lastChild;
    const mk=(label,fn,cls)=>{
      const b=document.createElement('button'); b.textContent=label; if(cls)b.className=cls;
      b.onclick=async()=>{try{await fn();loadDashboard()}catch(e){alert(e.message)}};
      actions.append(b);
    };
    if(u.username!==me.username){
      mk(u.role==='admin'?'Demote':'Make admin',()=>api(`/api/admin/users/${u.username}/role`,
        {method:'POST',body:JSON.stringify({role:u.role==='admin'?'member':'admin'})}),'ghost');
      mk(u.disabled?'Enable':'Disable',()=>api(`/api/admin/users/${u.username}/disable`,
        {method:'POST',body:JSON.stringify({disabled:!u.disabled})}),'ghost');
      mk('Delete',async()=>{
        if(!confirm('Delete @'+u.username+' permanently?'))return;
        await api(`/api/admin/users/${u.username}/delete`,{method:'POST',body:'{}'});
      },'danger');
    }else actions.textContent='(you)';
    tbody.append(tr);
    const card=document.createElement('article'); card.className='adminUserCard';
    const title=document.createElement('strong');
    title.textContent=`${u.profile?.avatar||'💬'} @${u.username}${u.profile?.displayName&&u.profile.displayName!==u.username?' · '+u.profile.displayName:''}`;
    const meta=document.createElement('p'); meta.className='small';
    meta.textContent=`${u.role} · ${u.disabled?'Disabled':(u.online?'Online':'Offline')} · invited by ${u.invitedBy?'@'+u.invitedBy:'—'} · ${u.createdAt?new Date(u.createdAt).toLocaleDateString():'—'}`;
    const cardActions=document.createElement('div'); cardActions.className='adminUserActions';
    if(u.username!==me.username){
      const add=(label,fn,cls)=>{
        const b=document.createElement('button'); b.type='button'; b.textContent=label; if(cls)b.className=cls;
        b.onclick=async()=>{try{await fn();loadDashboard()}catch(e){alert(e.message)}};
        cardActions.append(b);
      };
      add(u.role==='admin'?'Demote':'Make admin',()=>api(`/api/admin/users/${u.username}/role`,
        {method:'POST',body:JSON.stringify({role:u.role==='admin'?'member':'admin'})}),'ghost');
      add(u.disabled?'Enable':'Disable',()=>api(`/api/admin/users/${u.username}/disable`,
        {method:'POST',body:JSON.stringify({disabled:!u.disabled})}),'ghost');
      add('Delete',async()=>{
        if(!confirm('Delete @'+u.username+' permanently?'))return;
        await api(`/api/admin/users/${u.username}/delete`,{method:'POST',body:'{}'});
      },'danger');
    }else cardActions.textContent='You';
    card.append(title, meta, cardActions);
    cards.append(card);
  });
  const inv=$('adminInvites'); inv.innerHTML=invites.invites.length?'':'No invite codes yet.';
  invites.invites.slice().reverse().forEach(i=>{
    const row=document.createElement('div'); row.className='row';
    const label=document.createElement('span');
    label.textContent=`🎟️ by @${i.createdBy} · ${i.status}${i.usedBy?' by @'+i.usedBy:''}`;
    row.append(label);
    if(i.status==='active'){
      const b=document.createElement('button'); b.className='ghost'; b.textContent='Revoke';
      b.onclick=async()=>{await api('/api/admin/invites/revoke',{method:'POST',body:JSON.stringify({id:i.id})});loadDashboard()};
      row.append(b);
    }
    inv.append(row);
  });
  const audit=$('adminAudit');
  audit.innerHTML=overview.audit.length?'':'No admin actions yet.';
  overview.audit.forEach(a=>{
    const row=document.createElement('div'); row.className='row';
    row.textContent=`@${a.actor} · ${a.action} · @${a.target} · ${new Date(a.ts).toLocaleString()}`;
    audit.append(row);
  });
}
$('adminBtn').onclick=async()=>{
  closeCompose();
  document.body.classList.remove('chat-open');
  setDashboardOpen(true);
  try{await loadDashboard()}catch(e){alert(e.message);setDashboardOpen(false)}
};
$('dashClose').onclick=()=>{setDashboardOpen(false);showSidebarView('chats');setBottomNav('chats')};
$('adminUserSearch').addEventListener('input',()=>loadDashboard().catch(()=>{}));
$('dashRefresh').onclick=()=>loadDashboard().catch(e=>alert(e.message));
$('changePassBtn').onclick=async()=>{
  try{
    if($('newPass').value.length<8)throw new Error('New passphrase must be at least 8 characters');
    if($('newPass').value!==$('newPass2').value)throw new Error('New passphrases do not match');
    const vault=JSON.parse(localStorage.getItem('vault'));
    const oldKey=await deriveVaultKey($('curPass').value,unb64(vault.salt));
    await crypto.subtle.decrypt({name:'AES-GCM',iv:unb64(vault.iv)},oldKey,unb64(vault.ciphertext));
    const salt=crypto.getRandomValues(new Uint8Array(16));
    vaultKey=await deriveVaultKey($('newPass').value,salt);
    localStorage.setItem('vault',JSON.stringify({salt:b64(salt),iv:b64(new Uint8Array(12)),ciphertext:''}));
    save();
    $('curPass').value=$('newPass').value=$('newPass2').value='';
    if(sessionSaved)await saveSession();
    $('changePassHint').textContent='✅ Passphrase changed. Export a fresh encrypted backup from the login page after locking.';
  }catch(e){
    $('changePassHint').textContent='❌ '+(e.message.includes('operation-specific')?'Current passphrase is wrong':e.message);
  }
};
$('broadcastBtn').onclick=async()=>{
  const text=$('broadcastText').value.trim(); if(!text)return;
  const targets=adminUsersCache.filter(u=>u.username!==me.username&&!u.disabled);
  $('broadcastHint').textContent='Sending encrypted announcement to '+targets.length+' members…';
  let sent=0;
  for(const u of targets){
    try{
      contacts[u.username]??={publicKey:u.publicKey,profile:u.profile,messages:[]};
      contacts[u.username].publicKey=u.publicKey;
      await sendEnvelope(u.username,'message',
        {kind:'text',id:crypto.randomUUID(),ts:Date.now(),text:'📣 Announcement: '+text});
      sent++;
    }catch(e){console.warn('broadcast to',u.username,e)}
  }
  save(); renderContacts();
  $('broadcastText').value='';
  $('broadcastHint').textContent='✅ Sent to '+sent+' of '+targets.length+' members.';
};


// Sidebar tabs: Chats / Invites
function syncFab(){
  const onChats=!$('chatsView').classList.contains('hidden');
  const dashOpen=document.body.classList.contains('dash-open');
  const mobile=window.matchMedia('(max-width:820px)').matches;
  const mobileConversation=mobile&&document.body.classList.contains('chat-open');
  // The new-message button belongs on the chat list. On desktop that list stays visible beside the dashboard.
  $('fabNew').classList.toggle('hidden',!onChats||mobileConversation||(dashOpen&&mobile));
}
function showSidebarView(view){
  if(document.body.classList.contains('dash-open')) setDashboardOpen(false);
  $('chatsView').classList.toggle('hidden',view!=='chats');
  $('contactsView').classList.toggle('hidden',view!=='contacts');
  $('invitesView').classList.toggle('hidden',view!=='invites');
  $('settingsView').classList.toggle('hidden',view!=='settings');
  $('railChats').classList.toggle('active',view==='chats');
  $('railContacts').classList.toggle('active',view==='contacts');
  $('railInvites').classList.toggle('active',view==='invites');
  $('railSettings').classList.toggle('active',view==='settings');
  if(view!=='chats') closeCompose();
  if(view==='contacts'){renderContactBook(); syncInviteContacts()}
  if(view==='invites')loadInvites();
  if(view==='settings'){showSettingsHome(); fillSettings()}
  syncFab();
}
function applyProfile(profile){
  me.profile={displayName:profile?.displayName||me.username,avatar:profile?.avatar||'💬'};
  $('myAvatar').textContent=me.profile.avatar;
  $('settingsAvatar').textContent=me.profile.avatar;
  if($('settingsAvatarEdit')) $('settingsAvatarEdit').textContent=me.profile.avatar;
  const label=me.profile.displayName&&me.profile.displayName!==me.username?me.profile.displayName:'@'+me.username;
  $('settingsName').textContent=label;
  if($('settingsNameEdit')) $('settingsNameEdit').textContent=label;
  save();
}
function showSettingsHome(){
  $('settingsHome').classList.remove('hidden');
  $('settingsPage').classList.add('hidden');
}
function openSettingsPage(page){
  const titles={profile:'Profile',account:'Account',privacy:'Privacy',chats:'Chats',notifications:'Notifications',storage:'Storage',help:'Help'};
  $('settingsHome').classList.add('hidden');
  $('settingsPage').classList.remove('hidden');
  $('settingsPageTitle').textContent=titles[page]||'Settings';
  document.querySelectorAll('.settingsPanel').forEach(panel=>panel.classList.toggle('hidden',panel.dataset.page!==page));
  fillSettings();
}
function fillSettings(){
  const label=me.profile?.displayName&&me.profile.displayName!==me.username?me.profile.displayName:'@'+me.username;
  $('settingsAvatar').textContent=me.profile?.avatar||'💬';
  $('settingsName').textContent=label;
  $('settingsRole').textContent=me.role==='admin'?'Admin':'Member';
  $('settingsAvatarEdit').textContent=me.profile?.avatar||'💬';
  $('settingsNameEdit').textContent=label;
  $('settingsUsername').value='@'+me.username;
  $('settingsDisplayName').value=me.profile?.displayName||'';
  $('settingsAvatarPick').value=me.profile?.avatar||'💬';
  $('settingsAdmin').classList.toggle('hidden',me.role!=='admin');
  $('prefReceipts').checked=!!prefs.readReceipts;
  $('prefNotify').checked=!!prefs.notifications;
  $('prefDisappear').value=prefs.disappear||'0';
  $('notifyHint').textContent=!('Notification' in window)?'This browser does not support notifications.':Notification.permission==='denied'?'Notifications are blocked in the browser settings.':prefs.notifications?'Notifications are on for this device.':'Notifications are off.';
  const blockedBox=$('blockedList'); blockedBox.innerHTML='';
  if(!blocked.size) blockedBox.innerHTML='<p class="small">No blocked contacts.</p>';
  [...blocked].sort().forEach(name=>{
    const row=document.createElement('div'); row.className='blockedRow';
    const labelEl=document.createElement('span'); labelEl.textContent='@'+name;
    const btn=document.createElement('button'); btn.type='button'; btn.className='ghost'; btn.textContent='Unblock';
    btn.onclick=()=>{blocked.delete(name); save(); renderContacts(); fillSettings()};
    row.append(labelEl, btn); blockedBox.append(row);
  });
  const chats=[...Object.values(contacts),...Object.values(groups)];
  const messages=chats.reduce((sum,chat)=>sum+(chat.messages||[]).length,0);
  const vault=localStorage.getItem('vault')||'';
  $('storageStats').innerHTML=`<div><span>Chats</span><strong>${chats.length}</strong></div><div><span>Messages on this device</span><strong>${messages}</strong></div><div><span>Encrypted backup size</span><strong>${Math.max(1,Math.round(vault.length/1024))} KB</strong></div>`;
}
$('settingsProfileOpen').onclick=()=>openSettingsPage('profile');
$('settingsBack').onclick=showSettingsHome;
document.querySelectorAll('.settingsRow[data-settings]').forEach(btn=>{
  btn.onclick=()=>{
    if(btn.dataset.settings==='invite'){showSidebarView('invites');setBottomNav('invites');return}
    openSettingsPage(btn.dataset.settings);
  };
});
$('prefReceipts').onchange=()=>{prefs.readReceipts=$('prefReceipts').checked; savePrefs()};
$('prefDisappear').onchange=()=>{prefs.disappear=$('prefDisappear').value; savePrefs()};
$('prefNotify').onchange=async()=>{
  prefs.notifications=$('prefNotify').checked; savePrefs();
  if(prefs.notifications) await enablePush();
  else{
    try{
      const reg=await navigator.serviceWorker?.ready;
      const sub=await reg?.pushManager?.getSubscription();
      if(sub){
        await api('/api/push/unsubscribe',{method:'POST',body:JSON.stringify({endpoint:sub.endpoint})});
        await sub.unsubscribe();
      }
    }catch{}
  }
  fillSettings();
};
$('settingsAvatarPick').onchange=()=>{$('settingsAvatarEdit').textContent=$('settingsAvatarPick').value};
$('saveProfileBtn').onclick=async()=>{
  const hint=$('profileHint');
  try{
    const displayName=$('settingsDisplayName').value.trim()||me.username;
    const avatar=$('settingsAvatarPick').value;
    const r=await api('/api/profile',{method:'POST',body:JSON.stringify({profile:{displayName,avatar}})});
    applyProfile(r.profile);
    fillSettings();
    hint.textContent='Profile saved.';
  }catch(e){hint.textContent=e.message}
};
$('railChats').onclick=()=>{showSidebarView('chats');setBottomNav('chats')};
$('railContacts').onclick=()=>{showSidebarView('contacts');setBottomNav('contacts')};
$('railInvites').onclick=()=>{showSidebarView('invites');setBottomNav('invites')};
$('contactSearch').addEventListener('input',renderContactBook);
$('addContactForm').onsubmit=async e=>{
  e.preventDefault();
  const hint=$('contactBookHint');
  try{
    const n=$('contactBookName').value.trim().toLowerCase().replace(/^@/,'');
    if(!n)throw new Error('Enter a username');
    if(n===me.username)throw new Error('That is you');
    await ensureContact(n);
    $('contactBookName').value='';
    hint.textContent='Added @'+n;
    renderContactBook();
  }catch(err){hint.textContent=err.message}
};
$('railSettings').onclick=()=>{showSidebarView('settings');setBottomNav('settings')};
$('settingsExport').onclick=()=>$('exportVault').click();
$('settingsLock').onclick=()=>$('lock').click();
$('settingsAdmin').onclick=()=>$('adminBtn').click();
// Compose sheet (new chat / new group)
function openCompose(){
  showComposeHint('');
  $('contactName').value='';
  renderComposeContacts();
  $('composeSheet').classList.remove('hidden');
  setTimeout(()=>$('contactName').focus(),60);
}
function closeCompose(){$('composeSheet').classList.add('hidden')}
$('fabNew').onclick=openCompose;
$('composeClose').onclick=closeCompose;
$('composeSheet').addEventListener('click',e=>{if(e.target.id==='composeSheet')closeCompose()});
// Mobile bottom navigation
function setBottomNav(view){
  document.querySelectorAll('.bottomNavBtn').forEach(b=>
    b.classList.toggle('active',b.dataset.view===view));
}
document.querySelectorAll('.bottomNavBtn').forEach(btn=>{
  btn.onclick=()=>{
    const view=btn.dataset.view;
    if(view==='lock'){$('lock').click();return}
    if(view==='admin'){$('adminBtn').click();setBottomNav('admin');return}
    document.body.classList.remove('chat-open');
    setDashboardOpen(false);
    closeCompose();
    setBottomNav(view);
    syncFab();
    showSidebarView(view==='invites'||view==='settings'||view==='contacts'?view:'chats');
    if(view==='chats') window.scrollTo(0,0);
  };
});

async function start(){
  await loadPrivate();
  $('auth').classList.add('hidden'); $('app').classList.remove('hidden');
  $('myAvatar').textContent=me.profile?.avatar||'💬';
  $('status').textContent='@'+me.username+' · encrypted';
  try{
    const self=await api('/api/users/'+encodeURIComponent(me.username));
    me.role=self.role||me.role;
    if(self.profile) applyProfile(self.profile);
  }catch{}
  $('adminBtn').classList.toggle('hidden',me.role!=='admin');
  $('bottomAdminBtn').classList.toggle('hidden',me.role!=='admin');
  $('adminBadge').classList.toggle('hidden',me.role!=='admin');
  renderContacts(); poll(); heartbeat(); syncInviteContacts(); loadIceConfig(); enablePush(); unlockCallAudio();
  showSidebarView('chats');
  syncFab();
  setInterval(poll,700); setInterval(heartbeat,10000); setInterval(syncInviteContacts,10000);
  if(pendingCallAction||new URLSearchParams(location.search).get('incoming')) poll().then(applyCallAction);
}
document.addEventListener('pointerdown',unlockCallAudio,{passive:true});
document.addEventListener('visibilitychange',()=>{
  if(document.hidden||!me)return;
  poll().then(()=>{ if(pendingOffer) resumeIncomingCall(); applyCallAction(); });
});
window.addEventListener('focus',()=>{ if(me) poll().then(()=>{ if(pendingOffer) resumeIncomingCall(); }); });
window.addEventListener('resize',()=>{ if(me) syncFab(); });
if(navigator.serviceWorker){
  navigator.serviceWorker.addEventListener('message',e=>{
    if(e.data?.type==='incoming-call') poll();
    if(e.data?.type==='call-action'){
      pendingCallAction=e.data.action||pendingCallAction;
      poll().then(()=>{ if(pendingOffer) resumeIncomingCall(); applyCallAction(); });
    }
  });
}
const hint=localStorage.getItem('loginHint');
if(hint)$('loginUsername').value=hint;
$('server').value=apiBase();
showTab(!localStorage.getItem('vault'));
restoreSession();
if('serviceWorker' in navigator&&location.protocol.startsWith('http'))
  navigator.serviceWorker.register('sw.js').catch(()=>{});
