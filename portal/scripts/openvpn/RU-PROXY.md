# OpenVPN path to the Russian proxy

This is a separate OpenVPN server from the existing TCP `8443` and UDP `1194` services.

- Listen: TCP `8446`
- Interface: `tun2`
- Client subnet: `10.78.0.0/24`
- TCP exits through the Russian SOCKS proxy
- DNS is `10.11.0.1`
- Clients cannot reach the VPS, home LAN, or other VPN networks

```bash
sudo bash /opt/wireguard/port-forward-ui/scripts/openvpn/setup-ru-proxy-ovpn.sh
```

Import `/opt/openvpn/clients/ru-proxy.ovpn`. The file contains a private key.
