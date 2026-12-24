# Privet Books

Public site for `https://privetbooks.com`.

Cloudflare proxies the domain to this VPS. Caddy serves the static files from `/opt/truemail/www/privetbooks`.

```bash
sudo bash /opt/wireguard/port-forward-ui/scripts/sites/deploy-privetbooks.sh
```

Cloudflare needs:

- `privetbooks.com` A → `74.208.76.213`, proxied
- `www.privetbooks.com` CNAME → `privetbooks.com`, proxied
- SSL/TLS mode **Full (strict)**
- Apex and `www` both on HTTPS, with `www` redirecting to `https://privetbooks.com`
