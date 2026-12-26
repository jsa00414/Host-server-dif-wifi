# Privet Books

Public site for `https://privetbooks.com`.

Cloudflare proxies the domain to this VPS. Caddy serves the static files from `/opt/truemail/www/privetbooks`.

```bash
sudo bash /opt/wireguard/port-forward-ui/scripts/sites/deploy-privetbooks.sh
```

A manager key can edit the Privet Books site and the Truemailor public pages, over SFTP, as `privetbooks`:

```bash
sudo bash /opt/wireguard/port-forward-ui/scripts/sites/ensure-privetbooks-manager.sh --add-key 'ssh-ed25519 AAAA... comment'
sftp privetbooks@SERVER
```

The login is chrooted:
- `/site` is Privet Books
- `/truemailor` is `truemailor.com`
- `/truemailor-legal` is the privacy and terms pages served on `truemailor.com` and `mail.truemailor.com`

Cloudflare needs:

- `privetbooks.com` A → `74.208.76.213`, proxied
- `www.privetbooks.com` CNAME → `privetbooks.com`, proxied
- SSL/TLS mode **Full (strict)**
- Apex and `www` both on HTTPS, with `www` redirecting to `https://privetbooks.com`
