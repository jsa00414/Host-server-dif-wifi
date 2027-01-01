// Relay + mailbox server v2. Stores ONLY public keys, presence, and encrypted envelopes.
// It never receives private keys, passphrases, or plaintext messages/files.
const http = require('http');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const webpush = require('web-push');
const { openStore } = require('./store');

const PORT = process.env.PORT || 8080;
const ROOT = path.join(__dirname, '..', 'public');
const DATA_FILE = process.env.DATA_FILE || path.join(__dirname, 'data.json');
const DB_FILE = process.env.DB_FILE || path.join(__dirname, 'interchat.db');
const BACKUP_DIR = process.env.BACKUP_DIR || path.join(__dirname, '..', 'backups');
const MAX_BODY = 5_000_000;              // encrypted file/voice envelopes
const MESSAGE_TTL = 30 * 24 * 3600e3;    // undelivered ciphertext expires after 30 days
const store = openStore(DB_FILE, DATA_FILE);
let db = store.load();
db.invites ??= []; db.audit ??= [];
const VAPID_PUBLIC = process.env.VAPID_PUBLIC || '';
const VAPID_PRIVATE = process.env.VAPID_PRIVATE || '';
if (VAPID_PUBLIC && VAPID_PRIVATE) {
  webpush.setVapidDetails(process.env.VAPID_SUBJECT || 'mailto:admin@interchat.vpstruelord.com', VAPID_PUBLIC, VAPID_PRIVATE);
}
async function notifyUser(username, payload) {
  if (!VAPID_PUBLIC || !VAPID_PRIVATE) return;
  const subs = store.listPush(username);
  await Promise.all(subs.map(async row => {
    try {
      await webpush.sendNotification({
        endpoint: row.endpoint,
        keys: { p256dh: row.p256dh, auth: row.auth },
      }, JSON.stringify(payload));
    } catch (err) {
      if (err && (err.statusCode === 404 || err.statusCode === 410)) store.deletePush(row.endpoint);
    }
  }));
}
async function backupNow() {
  try {
    const dest = await store.backup(BACKUP_DIR, 48);
    console.log('backup', dest);
  } catch (err) {
    console.error('backup failed', err.message || err);
  }
}
backupNow();
setInterval(backupNow, 60 * 60 * 1000);
const STARTED_AT=Date.now();
const ADMIN_USERNAME=(process.env.ADMIN_USERNAME||'').trim().toLowerCase();
// Migration: guarantee an admin exists. ADMIN_USERNAME wins; otherwise earliest account.
(function ensureAdmin(){
  const names=Object.keys(db.users);
  if(ADMIN_USERNAME&&db.users[ADMIN_USERNAME])db.users[ADMIN_USERNAME].role='admin';
  else if(names.length&&!names.some(n=>db.users[n].role==='admin')){
    const first=names.sort((a,b)=>(db.users[a].createdAt||0)-(db.users[b].createdAt||0))[0];
    db.users[first].role='admin';
  }
})();
store.save(db);
function audit(actor,action,target){db.audit.push({id:crypto.randomUUID(),actor,action,target,ts:Date.now()});db.audit=db.audit.slice(-500)}
const save = () => store.save(db);
const sha = s => crypto.createHash('sha256').update(s).digest('hex');
const json = (res, code, obj) => {
  res.writeHead(code, {
    'Content-Type':'application/json','Access-Control-Allow-Origin':'*',
    'Access-Control-Allow-Headers':'Content-Type,Authorization','Access-Control-Allow-Methods':'GET,POST,OPTIONS',
    'X-Content-Type-Options':'nosniff','Referrer-Policy':'no-referrer'
  }); res.end(JSON.stringify(obj));
};
const body = req => new Promise((resolve, reject) => {
  let d=''; req.on('data',c=>{d+=c; if(d.length>MAX_BODY) req.destroy();});
  req.on('end',()=>{try{resolve(d?JSON.parse(d):{})}catch(e){reject(e)}});
});
function auth(req) {
  const token=(req.headers.authorization||'').replace('Bearer ','');
  if(!token) return null;
  const name=Object.keys(db.users).find(u=>db.users[u].tokenHash===sha(token));
  return name&&!db.users[name].disabled?name:null;
}
// Invite-only signup: existing members generate single-use codes (stored hashed, 7-day expiry).
const INVITE_TTL=7*24*3600e3;
function makeInviteCode(){
  const alphabet='ABCDEFGHJKMNPQRSTUVWXYZ23456789'; // no confusing 0/O/1/I/L
  const pick=n=>[...crypto.randomBytes(n)].map(b=>alphabet[b%alphabet.length]).join('');
  return `INTER-${pick(4)}-${pick(4)}`;
}
const normalizeCode=c=>String(c||'').trim().toUpperCase();
function findInvite(code){
  if(!code) return null;
  return db.invites.find(i=>i.codeHash===sha(normalizeCode(code)))||null;
}
function inviteStatus(i){
  if(i.revokedAt) return 'revoked';
  if(i.usedBy) return 'used';
  if(Date.now()>i.expiresAt) return 'expired';
  return 'active';
}
// Simple per-IP rate limit: 600 requests/minute
const hits=new Map();
function rateLimited(req){
  const ip=req.socket.remoteAddress||'?'; const now=Date.now();
  const arr=(hits.get(ip)||[]).filter(t=>now-t<60e3); arr.push(now); hits.set(ip,arr);
  return arr.length>600;
}
const mime={'.html':'text/html','.js':'text/javascript','.css':'text/css','.json':'application/json','.svg':'image/svg+xml','.webmanifest':'application/manifest+json'};

http.createServer(async(req,res)=>{
  const url=new URL(req.url,'http://x');
  if(req.method==='OPTIONS') return json(res,204,{});
  if(rateLimited(req)) return json(res,429,{error:'Too many requests'});
  try{
    db.inbox=db.inbox.filter(m=>Date.now()-m.ts<MESSAGE_TTL);
    if(url.pathname==='/api/server-info'&&req.method==='GET')
      return json(res,200,{inviteOnly:true,needsFirstAccount:Object.keys(db.users).length===0});
    if(url.pathname==='/api/push/key'&&req.method==='GET')
      return json(res,200,{publicKey:VAPID_PUBLIC||null});
    if(url.pathname==='/api/ice'&&req.method==='GET'){
      const host=(process.env.TURN_HOST||req.headers.host||'').split(':')[0];
      const user=process.env.TURN_USER||'';
      const pass=process.env.TURN_PASS||'';
      const iceServers=[{urls:['stun:stun.l.google.com:19302','stun:stun1.l.google.com:19302']}];
      if(host&&user&&pass){
        iceServers.push({
          urls:[
            `turn:${host}:3478?transport=udp`,
            `turn:${host}:3478?transport=tcp`
          ],
          username:user,
          credential:pass
        });
      }
      return json(res,200,{iceServers});
    }
    if(url.pathname==='/api/register'&&req.method==='POST'){
      const {username,publicKey,token,profile,inviteCode}=await body(req);
      const name=String(username||'').trim().toLowerCase();
      if(!/^[a-z0-9_.-]{3,32}$/.test(name)||!publicKey) return json(res,400,{error:'Username must be 3-32 chars: letters, numbers, _ . -'});
      const existing=db.users[name];
      if(existing&&(!token||existing.tokenHash!==sha(token))) return json(res,409,{error:'Username already taken on this server'});
      let invite=null;
      if(!existing&&Object.keys(db.users).length>0){
        invite=findInvite(inviteCode);
        if(!invite||inviteStatus(invite)!=='active')
          return json(res,403,{error:'A valid invite code from an existing member is required to sign up'});
      }
      const newToken=token||crypto.randomBytes(32).toString('hex');
      const cleanProfile=existing?.profile||{displayName:String(profile?.displayName||name).slice(0,40),avatar:String(profile?.avatar||'💬').slice(0,4)};
      if(existing?.disabled) return json(res,403,{error:'This account has been disabled by an admin'});
      const isFirstAccount=!existing&&Object.keys(db.users).length===0;
      const role=existing?.role||(isFirstAccount||name===ADMIN_USERNAME?'admin':'member');
      db.users[name]={publicKey,profile:cleanProfile,role,disabled:!!existing?.disabled,
        invitedBy:existing?.invitedBy||(invite?invite.createdBy:null),
        tokenHash:sha(newToken),createdAt:existing?.createdAt||Date.now(),lastSeen:Date.now()};
      if(invite){invite.usedBy=name;invite.usedAt=Date.now();}
      save(); return json(res,200,{username:name,token:newToken,role:db.users[name].role,invitedBy:db.users[name].invitedBy});
    }
    if(url.pathname.startsWith('/api/users/')&&req.method==='GET'){
      const name=decodeURIComponent(url.pathname.split('/').pop()).toLowerCase();
      const u=db.users[name]; if(!u) return json(res,404,{error:'User not found'});
      const viewer=auth(req);
      return json(res,200,{username:name,publicKey:u.publicKey,profile:u.profile||{displayName:name,avatar:'💬'},role:u.role||'member',online:Date.now()-(u.lastSeen||0)<20000,lastSeen:u.lastSeen||null,...(viewer===name&&u.invitedBy?{invitedBy:u.invitedBy}:{})});
    }
    const me=auth(req);
    if(url.pathname==='/api/profile'&&req.method==='POST'){
      if(!me) return json(res,401,{error:'Not signed in'});
      const {profile}=await body(req);
      const current=db.users[me].profile||{displayName:me,avatar:'💬'};
      const displayName=String(profile?.displayName||current.displayName||me).trim().slice(0,40)||me;
      const avatar=String(profile?.avatar||current.avatar||'💬').slice(0,4);
      db.users[me].profile={displayName,avatar};
      save();
      return json(res,200,{profile:db.users[me].profile});
    }
    if(url.pathname==='/api/invites/validate'&&req.method==='POST'){
      const {code}=await body(req);
      const invite=findInvite(code);
      if(!invite||inviteStatus(invite)!=='active')
        return json(res,403,{valid:false,error:'That invite code is invalid, used, revoked, or expired'});
      return json(res,200,{valid:true,invitedBy:invite.createdBy,expiresAt:invite.expiresAt});
    }
    if(url.pathname==='/api/invites'&&req.method==='POST'){
      if(!me) return json(res,401,{error:'Not signed in'});
      const active=db.invites.filter(i=>i.createdBy===me&&inviteStatus(i)==='active');
      if(active.length>=10) return json(res,429,{error:'You already have 10 active invite codes. Revoke one first.'});
      const code=makeInviteCode();
      const invite={id:crypto.randomUUID(),codeHash:sha(code),createdBy:me,createdAt:Date.now(),expiresAt:Date.now()+INVITE_TTL,usedBy:null,usedAt:null,revokedAt:null};
      db.invites.push(invite); save();
      return json(res,201,{id:invite.id,code,expiresAt:invite.expiresAt});
    }
    if(url.pathname==='/api/invites'&&req.method==='GET'){
      if(!me) return json(res,401,{error:'Not signed in'});
      return json(res,200,{invites:db.invites.filter(i=>i.createdBy===me)
        .map(i=>({id:i.id,status:inviteStatus(i),createdAt:i.createdAt,expiresAt:i.expiresAt,usedBy:i.usedBy}))});
    }
    if(url.pathname==='/api/invites/revoke'&&req.method==='POST'){
      if(!me) return json(res,401,{error:'Not signed in'});
      const {id}=await body(req);
      const invite=db.invites.find(i=>i.id===id&&i.createdBy===me);
      if(!invite) return json(res,404,{error:'Invite not found'});
      invite.revokedAt=Date.now(); save(); return json(res,200,{ok:true});
    }

    // ---- Admin dashboard APIs (admin role only; message contents stay encrypted) ----
    const isAdmin=me&&db.users[me].role==='admin';
    if(url.pathname.startsWith('/api/admin/')&&!isAdmin)
      return json(res,403,{error:'Admin access required'});
    if(url.pathname==='/api/admin/overview'&&req.method==='GET'){
      const users=Object.values(db.users);
      return json(res,200,{
        users:users.length,
        admins:users.filter(u=>u.role==='admin').length,
        disabled:users.filter(u=>u.disabled).length,
        online:users.filter(u=>Date.now()-(u.lastSeen||0)<20000).length,
        invitesActive:db.invites.filter(i=>inviteStatus(i)==='active').length,
        invitesUsed:db.invites.filter(i=>i.usedBy).length,
        queuedMessages:db.inbox.length,
        uptimeSeconds:Math.floor((Date.now()-STARTED_AT)/1000),
        audit:db.audit.slice(-30).reverse(),
      });
    }
    if(url.pathname==='/api/admin/users'&&req.method==='GET'){
      return json(res,200,{users:Object.entries(db.users).map(([username,u])=>({
        username,profile:u.profile,role:u.role||'member',disabled:!!u.disabled,
        createdAt:u.createdAt,lastSeen:u.lastSeen,invitedBy:u.invitedBy||null,
        online:Date.now()-(u.lastSeen||0)<20000,publicKey:u.publicKey,
      })).sort((a,b)=>(a.createdAt||0)-(b.createdAt||0))});
    }
    if(url.pathname==='/api/admin/invites'&&req.method==='GET'){
      return json(res,200,{invites:db.invites.map(i=>({
        id:i.id,createdBy:i.createdBy,status:inviteStatus(i),
        createdAt:i.createdAt,expiresAt:i.expiresAt,usedBy:i.usedBy}))});
    }
    const adminUserMatch=url.pathname.match(/^\/api\/admin\/users\/([^/]+)\/(role|disable|delete)$/);
    if(adminUserMatch&&req.method==='POST'){
      const target=decodeURIComponent(adminUserMatch[1]).toLowerCase(), action=adminUserMatch[2];
      const user=db.users[target];
      if(!user) return json(res,404,{error:'User not found'});
      const data=await body(req);
      if(action==='role'){
        if(!['admin','member'].includes(data.role)) return json(res,400,{error:'Role must be admin or member'});
        if(target===me&&data.role!=='admin') return json(res,400,{error:'You cannot demote yourself'});
        user.role=data.role; audit(me,'set-role:'+data.role,target);
      }else if(action==='disable'){
        if(target===me) return json(res,400,{error:'You cannot disable yourself'});
        user.disabled=!!data.disabled; audit(me,data.disabled?'disable':'enable',target);
      }else if(action==='delete'){
        if(target===me) return json(res,400,{error:'You cannot delete yourself'});
        delete db.users[target];
        db.inbox=db.inbox.filter(m=>m.to!==target&&m.from!==target);
        audit(me,'delete-user',target);
      }
      save(); return json(res,200,{ok:true});
    }
    if(url.pathname==='/api/admin/invites/revoke'&&req.method==='POST'){
      const {id}=await body(req);
      const invite=db.invites.find(i=>i.id===id);
      if(!invite) return json(res,404,{error:'Invite not found'});
      invite.revokedAt=Date.now(); audit(me,'revoke-invite',invite.createdBy);
      save(); return json(res,200,{ok:true});
    }
    if(url.pathname==='/api/presence'&&req.method==='POST'){
      if(!me) return json(res,401,{error:'Not signed in'});
      db.users[me].lastSeen=Date.now(); save(); return json(res,200,{ok:true});
    }
    if(url.pathname==='/api/push/subscribe'&&req.method==='POST'){
      if(!me) return json(res,401,{error:'Not signed in'});
      const sub=await body(req);
      if(!sub?.endpoint||!sub?.keys?.p256dh||!sub?.keys?.auth) return json(res,400,{error:'Invalid subscription'});
      store.upsertPush(me, sub);
      return json(res,200,{ok:true});
    }
    if(url.pathname==='/api/push/unsubscribe'&&req.method==='POST'){
      if(!me) return json(res,401,{error:'Not signed in'});
      const {endpoint}=await body(req);
      store.deletePushForUser(me, endpoint||null);
      return json(res,200,{ok:true});
    }
    if(url.pathname==='/api/messages'&&req.method==='POST'){
      if(!me) return json(res,401,{error:'Not signed in'});
      const {to,type,iv,ciphertext,groupId,notify}=await body(req);
      if(!db.users[to]||!iv||!ciphertext) return json(res,400,{error:'Recipient, iv and ciphertext required'});
      if(db.inbox.filter(m=>m.to===to).length>1000) return json(res,429,{error:'Recipient mailbox full'});
      const msg={id:crypto.randomUUID(),from:me,to,type:type||'message',groupId:groupId||null,iv,ciphertext,ts:Date.now()};
      db.inbox.push(msg); save();
      const shouldNotify = notify===true || (notify!==false && (type||'message')==='message');
      if(shouldNotify){
        const isCall = notify===true && (type||'')==='signal';
        notifyUser(to, {
          kind: isCall ? 'call' : 'message',
          title: isCall ? 'Incoming call' : 'Interchat',
          body: isCall ? `@${me} is calling` : `New message from @${me}`,
          url: isCall ? '/?incoming=1' : '/',
        }).catch(()=>{});
      }
      return json(res,201,{id:msg.id});
    }
    if(url.pathname==='/api/inbox'&&req.method==='GET'){
      if(!me) return json(res,401,{error:'Not signed in'});
      return json(res,200,{messages:db.inbox.filter(m=>m.to===me)});
    }
    if(url.pathname==='/api/ack'&&req.method==='POST'){
      if(!me) return json(res,401,{error:'Not signed in'});
      const {ids}=await body(req);
      db.inbox=db.inbox.filter(m=>!(m.to===me&&(ids||[]).includes(m.id))); save();
      return json(res,200,{ok:true});
    }
    if(url.pathname.startsWith('/api/')) return json(res,404,{error:'Not found'});
    let file=url.pathname==='/'?'/index.html':url.pathname;
    const full=path.normalize(path.join(ROOT,file));
    if(!full.startsWith(ROOT)||!fs.existsSync(full)||fs.statSync(full).isDirectory()){res.writeHead(404);return res.end('Not found')}
    res.writeHead(200,{'Content-Type':mime[path.extname(full)]||'application/octet-stream','X-Content-Type-Options':'nosniff','Cache-Control':'no-cache'});
    fs.createReadStream(full).pipe(res);
  }catch(e){json(res,500,{error:String(e.message||e)})}
}).listen(PORT,'0.0.0.0',()=>console.log(`ɨռȶɛʀчат: http://0.0.0.0:${PORT}`));
