# WireGuard path to the Russian proxy

This is a separate WireGuard interface from wg-easy.

- Interface: `wg-ru`
- Listen: UDP `51830`
- Client subnet: `10.77.0.0/24`
- TCP from that subnet is redirected to Xray `:18083`, which exits through the configured SOCKS proxy
- Other UDP is dropped so it does not leave from the VPS public IP
- DNS for clients is `10.11.0.1`
- Clients cannot reach the VPS, home LAN, or other VPN networks on this path

Existing WireGuard on UDP `5000` is unchanged.

```bash
sudo bash /opt/wireguard/port-forward-ui/scripts/wireguard/setup-ru-proxy-wg.sh
```

Import `/opt/wireguard/ru-proxy/client.conf` on the device that should use this path. The file contains a private key.
