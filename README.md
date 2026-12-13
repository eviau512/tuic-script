# tuic script

A one-click TUIC script based upon Misaka🍥 の tuic-script

- EN translated
- Self-signed (IPv4 + IPv6 SAN) / Bing / ACME / custom TLS certificate setup
- TLS certificate (PEM) shown after config for Xray / client verification
- Kernel QUIC/TCP optimization (`BBR + fq`, 16 MB `rmem_max` / `wmem_max`, MTU probing) via `/etc/sysctl.d/99-tuic-tuning.conf` (menu option `8` or `bash tuic.sh --migrate` automatically detects existing `/etc/tuic/tuic.json` and migrates/optimizes in place without changing UUID/password/port/certs)
- TUIC V5 server tuning (`zero_rtt_handshake`, `dual_stack`, `udp_relay_ipv6`, 16 MB send/receive windows, tightened `max_idle_time` / `gc_interval` / `gc_lifetime` to prevent leaked UDP sockets)
- Client configs & share URIs default to `native` UDP relay + 0-RTT and properly bracket dual-stack IPv6 addresses (`[ipv6]:port`)

## Deploy

### tuic V4 + V5

```shell
wget -N https://raw.githubusercontent.com/eviau512/tuic-script/refs/heads/main/tuic.sh && bash tuic.sh
```

### Non-interactive migration/optimization on an existing TUIC V5 VPS

```shell
bash tuic.sh --migrate
```

## Support Original author

Afdian：https://afdian.net/a/Misaka-blog

![afdian-Misaka の site](https://user-images.githubusercontent.com/122191366/211533469-351009fb-9ae8-4601-992a-abbf54665b68.jpg)
