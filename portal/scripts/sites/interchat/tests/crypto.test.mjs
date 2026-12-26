// Simulates Alice and Bob using the same ECDH P-256 + AES-GCM scheme as public/app.js
const enc=new TextEncoder(), dec=new TextDecoder();
async function person(){const p=await crypto.subtle.generateKey({name:'ECDH',namedCurve:'P-256'},true,['deriveKey']);return p}
async function shared(mine,theirs){return crypto.subtle.deriveKey({name:'ECDH',public:theirs},mine,{name:'AES-GCM',length:256},false,['encrypt','decrypt'])}
const alice=await person(), bob=await person();
const aKey=await shared(alice.privateKey,bob.publicKey), bKey=await shared(bob.privateKey,alice.publicKey);
const iv=crypto.getRandomValues(new Uint8Array(12));
const ct=await crypto.subtle.encrypt({name:'AES-GCM',iv},aKey,enc.encode('hello bob'));
const pt=await crypto.subtle.decrypt({name:'AES-GCM',iv},bKey,ct);
if(dec.decode(pt)!=='hello bob') throw new Error('round-trip failed');
console.log('crypto round-trip OK; ciphertext bytes:',ct.byteLength);

// Group key: one AES-GCM key shared by members, distributed pairwise-encrypted
const groupKey=await crypto.subtle.generateKey({name:'AES-GCM',length:256},true,['encrypt','decrypt']);
const gIv=crypto.getRandomValues(new Uint8Array(12));
const gCt=await crypto.subtle.encrypt({name:'AES-GCM',iv:gIv},groupKey,enc.encode('group hello'));
const gPt=await crypto.subtle.decrypt({name:'AES-GCM',iv:gIv},groupKey,gCt);
if(dec.decode(gPt)!=='group hello') throw new Error('group round-trip failed');
console.log('group-key round-trip OK');

// Vault: PBKDF2 passphrase wrapping, wrong passphrase must fail
const salt=crypto.getRandomValues(new Uint8Array(16));
async function vaultKey(pass){
  const base=await crypto.subtle.importKey('raw',enc.encode(pass),'PBKDF2',false,['deriveKey']);
  return crypto.subtle.deriveKey({name:'PBKDF2',salt,iterations:210000,hash:'SHA-256'},base,{name:'AES-GCM',length:256},false,['encrypt','decrypt']);
}
const vk=await vaultKey('correct horse battery');
const vIv=crypto.getRandomValues(new Uint8Array(12));
const vCt=await crypto.subtle.encrypt({name:'AES-GCM',iv:vIv},vk,enc.encode('private identity'));
let rejected=false;
try{await crypto.subtle.decrypt({name:'AES-GCM',iv:vIv},await vaultKey('wrong passphrase'),vCt)}catch{rejected=true}
if(!rejected) throw new Error('wrong passphrase was accepted');
console.log('vault passphrase test OK');
