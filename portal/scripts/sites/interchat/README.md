# ɨռȶɛʀчат v2 — web + app

A WhatsApp-style, end-to-end encrypted text messenger you can run as a website, install as a phone app (PWA), or wrap as native Android/iOS apps with Capacitor. One codebase serves web and app.

## First-account fix (v19)
On a brand-new server (no accounts yet), signup step 1 now detects that state via `/api/server-info` and lets the first account through with no invite code — it becomes the admin and invites everyone else. Once any account exists, invite-only signup works exactly as before. (v17/v18 blocked this in the signup screen, so a fresh clean server could not create its first account.) This build is clean: no seeded admin backup and no server data inside.

## Secure stay signed in (v22)
Login persists after reload, but the saved session is now stored safely: the vault key is kept as a non-extractable CryptoKey in IndexedDB, so it can be used by the app on that device but its raw bytes cannot be read out of storage or copied to another device. (v21 stored the raw key in localStorage, where anyone with the browser profile could copy it and decrypt the vault without the passphrase. v22 removes that legacy entry automatically on first load.) Pressing Lock clears the saved session and asks for the passphrase again. Untick "Stay signed in on this device" on shared devices. Changing your passphrase refreshes the saved session. This build is clean: no seeded admin backup and no server data inside.

## Full mobile ability (v20)
Mobile now has every desktop ability with messages always reachable: the chat list is the home screen and scrolls properly above the bottom navigation, tapping a chat opens the full-screen conversation (message history, composer, attach, voice note, reactions/replies/delete, P2P connect, audio/video calls, disappearing messages, in-chat search, block), and the back button returns to the list. Fixed the layout so the sidebar/chat list/message area flex and scroll within 100dvh instead of pushing chats below the fold.

## Clean messenger layout (v18)
The chats screen was recreated like WhatsApp/Messenger: slim app bar (logo + ɨռȶɛʀчат + your avatar/admin badge), @username line, pill search, an Active-now avatar row for online contacts, a clean chat list (big round avatars, @username, preview, time, online dots), and a floating ✏️ button opening a New message sheet (chat by username + new group). The big hero banner, profile chip, start-a-chat card, and duplicate New group rows are gone. Invites tab uses the same slim app bar.

## Admin checkbox removed (v17)
The "Create the @admin account" checkbox was removed from signup. Every new account now joins with an invite code from an existing member; there is no admin-claim bypass in the UI or on the server. Existing admins (including the seeded starting @admin and the earliest account on older servers) keep their role and dashboard.

## New header design (v16)
The plain "Chats + brand pill" row was replaced with a gradient hero header: glass logo tile, ɨռȶɛʀчат wordmark, big white title, tagline, and a lock badge over soft radial highlights. The Invites tab uses the same hero with a 🎟️ logo.

## Invites on its own tab (v15)
Invite controls were removed from the chats screen. Invites now live on their own tab — 🎟️ in the mobile bottom navigation and the desktop icon rail — with the generate-code card and your invite code list (active/used/expired, revoke). The chats screen keeps search, start-a-new-chat, New group, and recent chats only.

## Starting @admin account (v14)
This build ships with a ready-made starting admin: `server/data.json` already contains **@admin** (admin role), and `admin/` contains `STARTING-ADMIN.txt` (username + temporary passphrase + first-sign-in steps) and `admin-vault-backup.json` (import it on the login page, then sign in as `admin`). Change the passphrase immediately in the dashboard (**🔐 Change my passphrase**), export a fresh backup, then delete the `admin/` folder. Keep those files private — backup + passphrase = full admin. Note: if you already have a server with users, this seeded `data.json` replaces it; keep your existing data file instead and use your earliest account (already admin).

## Recreated chats screen (v13)
The chats sidebar/home screen was rebuilt: big Chats title with brand pill, a profile chip (@username, encrypted, admin badge that no longer wraps), pill search, a "Start a new chat" card (@username + Chat button), Invite / New group action buttons opening tidy panels, a Recent chats heading, and polished chat rows with online dots and previews.

## Create the @admin account (v12)
On the signup wizard's first step, tick **🛠️ Create the @admin account for this server** — username locks to `@admin`, no invite code is needed, and the account gets the admin role + dashboard. It only works while no admin exists yet; once @admin is created it cannot be claimed again, and everyone else still needs an invite from a member.

## Full mobile version (v11)
On phones (≤820px) ɨռȶɛʀчат becomes a full mobile app: a fixed **bottom navigation bar** (💬 Chats · ✏️ New · 🎟️ Invites · 🛠️ Admin for admins · 🔒 Lock) with safe-area padding for notched phones, one-pane chat list → conversation flow with a back button (bottom bar hides inside a chat so the composer sits at the thumb), 44px+ touch targets, 16px inputs to prevent iOS focus zoom, and a mobile-tuned login, signup wizard, and admin dashboard. Installable as a PWA or wrapped with Capacitor for Android/iOS from the same code.

## Usernames first, no fingerprint shown (v10)
People are identified by **@username** everywhere: chat list, chat header (with online status instead of a key fingerprint), group member lists, your own status line, and the admin dashboard (with search by @username). Display name is optional and secondary. Key fingerprints are no longer shown in the UI; encryption is unchanged.

## Admin account & dashboard (v9)
The **first account created on a server is automatically the admin**. On an existing server, the earliest account is promoted to admin automatically; you can also force one with `ADMIN_USERNAME=alice npm start`. Admins see a 🛠️ button in the icon rail opening a full dashboard: stat cards (users, online, admins, invites, queued encrypted messages, uptime), a users table (promote/demote, disable/enable, delete), all invite codes with revoke, an encrypted broadcast announcement to every member, and an admin audit log. Admins cannot read messages — contents stay end-to-end encrypted; the dashboard shows accounts and metadata only. You cannot demote, disable, or delete yourself.

## Step-by-step signup (v8)
Signup is an organized arrow-step wizard: **1 Invite ➜ 2 Profile ➜ 3 Passphrase ➜ 4 Review & create**, with Back/Next buttons, a progress indicator (completed steps get ✓ and can be clicked to revisit), validation at each step (invite code checked with the server, username availability, passphrase match), and a review summary before the account is created.

## Invite-only signup (v7)
New accounts require a single-use invite code (`INTER-XXXX-XXXX`, valid 7 days) from someone who already has an account. Signed-in members generate codes from **🎟️ Invite someone** in the sidebar, see which are active/used, and can revoke them. Codes are stored hashed on the server and enforced at registration — no code, no account. The very first account on a brand-new server is the exception (it bootstraps the server, then invites everyone else).

## New clean design (v5)
A whole new light, organized design for ɨռȶɛʀчат: soft gradient brand (violet → blue → teal), slim icon rail, white chat-list sidebar with rounded active states, Messenger-style gradient bubbles, pill composer, rounded login card on a soft gradient backdrop, and one-pane mobile layout with back button. Same features and encryption underneath.

## Clean WhatsApp/Messenger-style UI (v4)
Flush full-screen app shell: chat-list sidebar (avatars, online dots, last-message previews, times, search) beside the conversation pane, WhatsApp-style bubbles and composer, icon call/P2P buttons, overflow menu for disappearing messages/search/block, welcome empty state, and a WhatsApp Web-style login card over a green-to-blue header. On phones it switches to one pane at a time with a back button, like the mobile apps.

## Login page (v3)
A full sign-in / create-account page: branded split layout, tabs, username availability check, display name + avatar picker (shown to contacts), passphrase strength meter, confirm passphrase, show/hide passphrase, Caps Lock warning, remember-username, inline errors, advanced server URL, and a forgot-passphrase panel explaining backup import (there is no server-side reset, by design).

## What works now (v2)
- **Passphrase-locked vault:** identity, contacts, groups and history are encrypted at rest on the device (PBKDF2 210k iterations + AES-256-GCM). Export/import an encrypted backup file. Forgotten passphrase = unrecoverable, by design.
- **Group chats:** a random group key is generated and sent to each member inside their pairwise encrypted channel; group messages are encrypted with the group key and relayed as ciphertext.
- **Files, images and voice notes** (up to ~2 MB), encrypted like text.
- **Audio/video calls** over WebRTC with encrypted signaling.
- **Reactions, replies, delete-for-everyone, read receipts (✓/✓✓), typing indicators, disappearing messages (10s/1m/1h), online presence, blocking, and in-chat search.**
- Server hardening: rate limiting, 30-day expiry for undelivered ciphertext, mailbox caps, security headers.
- Identity key pair generated on the device (ECDH P-256). The private key never leaves the device.
- Add a contact by username; the server gives you their public key.
- Every message is encrypted with AES-256-GCM before it leaves the device.
- Relay mode: the server stores/forwards ciphertext only (for offline delivery). It cannot read messages.
- Peer-to-peer mode: press **Connect peer-to-peer**. Encrypted WebRTC signaling is relayed, then messages travel directly device-to-device over a WebRTC data channel (still AES-GCM encrypted). If P2P fails (strict NAT), relay mode still works.
- Key fingerprint shown per contact — verify it through another channel.
- Installable PWA: open the site on a phone browser and choose "Add to Home Screen".

## Run the website (2 minutes)
Requirements: Node.js 18+.
```bash
cd interchat
npm install
npm start
```
Open http://localhost:8080 in two browsers (or one normal + one private window):
1. Register `alice` in the first, `bob` in the second.
2. As Alice, add contact `bob`; as Bob, add contact `alice`.
3. Send messages. Then press **Connect peer-to-peer** on one side and keep chatting.

## Put it online
Deploy this folder to any Node host (Render, Railway, Fly.io, a VPS) and use the HTTPS URL.
HTTPS is required: browsers only allow WebCrypto/WebRTC/service workers on secure origins (localhost is the exception).
Set `PORT` if your host requires it. Server data (public keys + encrypted mailbox) is in `server/interchat.db`. On first start the server migrates a legacy `server/data.json` if present, then writes hourly backups to `backups/` (keeps 48). Push notifications need `VAPID_PUBLIC` and `VAPID_PRIVATE`.

## Build phone apps from the same code
```bash
npm install
npx cap add android   # needs Android Studio
npx cap add ios       # needs a Mac with Xcode + Apple developer account for distribution
npx cap sync
npx cap open android  # or: npx cap open ios
```
In the native app, enter your deployed server URL (e.g. `https://chat.example.com`) on the sign-in screen, since the app bundle has no server of its own.

## Security notes — read before trusting it
This is a working prototype, **not** an audited production messenger:
- It uses a static ECDH shared secret per contact. WhatsApp/Signal use the Signal Protocol (X3DH + Double Ratchet) for forward secrecy and post-compromise security. Adopt a vetted Signal Protocol library before real use; do not invent more crypto.
- Private keys and decrypted chat history are in browser local storage in this prototype. Production: non-extractable keys in IndexedDB (web) / Secure Enclave & Keystore (native), encrypted local database.
- The server sees metadata: who talks to whom, when, and message sizes. It cannot read contents.
- Username claiming is first-come with a device token. Production needs real account recovery, phone/email verification, contact discovery privacy, spam/abuse controls, push notifications (APNs/FCM), group chats, media, voice/video calls, backups, and a security audit.

## Roadmap to "full WhatsApp-like"
1. Signal Protocol library + safety numbers/QR verification
2. Groups, media/files, voice notes, disappearing messages
3. Push notifications + offline queue hardening, multi-device sync
4. Voice/video calls over WebRTC with TURN servers
5. Database + rate limiting + abuse reporting, then independent security audit

## Layout
- `public/` — web + PWA + Capacitor app client (`app.js` is the crypto/chat logic)
- `server/server.js` — Node relay/mailbox (ciphertext only), SQLite store, Web Push
- `server/store.js` — SQLite persistence, one-time `data.json` migration, backups
- `tests/crypto.test.mjs` — Alice/Bob encrypt-decrypt round-trip test (`npm test`)
