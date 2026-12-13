#!/bin/bash

export LANG=en_US.UTF-8
export PATH="/usr/local/bin:$PATH"

RED="\033[31m"
GREEN="\033[32m"
YELLOW="\033[33m"
PLAIN="\033[0m"

red(){
    echo -e "\033[31m\033[01m$1\033[0m"
}

green(){
    echo -e "\033[32m\033[01m$1\033[0m"
}

yellow(){
    echo -e "\033[33m\033[01m$1\033[0m"
}

REGEX=("debian" "ubuntu" "centos|red hat|kernel|oracle linux|alma|rocky" "amazon linux" "fedora")
RELEASE=("Debian" "Ubuntu" "CentOS" "CentOS" "Fedora")
PACKAGE_UPDATE=("apt-get update" "apt-get update" "yum -y update" "yum -y update" "yum -y update")
PACKAGE_INSTALL=("apt -y install" "apt -y install" "yum -y install" "yum -y install" "yum -y install")
PACKAGE_REMOVE=("apt -y remove" "apt -y remove" "yum -y remove" "yum -y remove" "yum -y remove")
PACKAGE_UNINSTALL=("apt -y autoremove" "apt -y autoremove" "yum -y autoremove" "yum -y autoremove" "yum -y autoremove")

SYSTEM=""
int=0
ip=""
ipv4=""
ipv6=""
finaldomain=""
snidomain=""
cert_path=""
key_path=""
domain=""
insecure_flag=0
TUIC_CONF_DIR="${TUIC_CONF_DIR:-/etc/tuic}"
TUIC_CLIENT_DIR="${TUIC_CLIENT_DIR:-/root/tuic}"

init_env(){
    [[ $EUID -ne 0 ]] && red "Note: Please run the script as root." && exit 1

    local CMD=(
        "$(grep -i pretty_name /etc/os-release 2>/dev/null | cut -d \" -f2)"
        "$(hostnamectl 2>/dev/null | grep -i system | cut -d : -f2)"
        "$(lsb_release -sd 2>/dev/null)"
        "$(grep -i description /etc/lsb-release 2>/dev/null | cut -d \" -f2)"
        "$(grep . /etc/redhat-release 2>/dev/null)"
        "$(grep . /etc/issue 2>/dev/null | cut -d \\ -f1 | sed '/^[ ]*$/d')"
    )

    local SYS=""
    for i in "${CMD[@]}"; do
        SYS="$i" && [[ -n $SYS ]] && break
    done

    for ((int = 0; int < ${#REGEX[@]}; int++)); do
        if [[ $(echo "$SYS" | tr '[:upper:]' '[:lower:]') =~ ${REGEX[int]} ]]; then
            SYSTEM="${RELEASE[int]}"
            [[ -n $SYSTEM ]] && break
        fi
    done

    [[ -z $SYSTEM ]] && red "Currently, your VPS operating system is not supported!" && exit 1

    if [[ -z $(type -P curl) ]]; then
        if [[ $SYSTEM != "CentOS" ]]; then
            ${PACKAGE_UPDATE[int]}
        fi
        ${PACKAGE_INSTALL[int]} curl
    fi
}

install_base_deps(){
    if [[ $SYSTEM != "CentOS" ]]; then
        ${PACKAGE_UPDATE[int]}
    fi

    local pkgs=(wget curl sudo openssl)
    if [[ -z $(type -P ss) ]]; then
        if [[ $SYSTEM == "CentOS" ]]; then
            pkgs+=(iproute)
        else
            pkgs+=(iproute2)
        fi
    fi
    if [[ -z $(type -P dig) ]]; then
        if [[ $SYSTEM == "CentOS" || $SYSTEM == "Fedora" ]]; then
            pkgs+=(bind-utils)
        else
            pkgs+=(dnsutils)
        fi
    fi

    ${PACKAGE_INSTALL[int]} "${pkgs[@]}"
}

archAffix(){
    case "$(uname -m)" in
        x86_64 | amd64 ) echo 'amd64' ;;
        armv8 | arm64 | aarch64 ) echo 'arm64' ;;
        * ) red "Unsupported CPU architecture!" && exit 1 ;;
    esac
}

validate_ip4(){
    local addr="$1"
    [[ $addr =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    local IFS='.'
    local o1 o2 o3 o4
    read -r o1 o2 o3 o4 <<< "$addr"
    (( o1 <= 255 && o2 <= 255 && o3 <= 255 && o4 <= 255 ))
}

validate_ip6(){
    local addr="$1"
    [[ $addr == *:* && $addr =~ ^[0-9a-fA-F:]+$ ]]
}

fetch_ip4(){
    local candidate=""
    local url
    for url in "https://api4.ipify.org" "https://ipv4.icanhazip.com" "https://ip.sb"; do
        candidate=$(curl -s4m6 "$url" 2>/dev/null | tr -d '[:space:]')
        if validate_ip4 "$candidate"; then
            echo "$candidate"
            return 0
        fi
    done
    return 1
}

fetch_ip6(){
    local candidate=""
    local url
    for url in "https://api6.ipify.org" "https://ipv6.icanhazip.com" "https://ip.sb"; do
        candidate=$(curl -s6m6 "$url" 2>/dev/null | tr -d '[:space:]')
        if validate_ip6 "$candidate"; then
            echo "$candidate"
            return 0
        fi
    done
    return 1
}

realip(){
    ipv4=$(fetch_ip4 || true)
    ipv6=$(fetch_ip6 || true)
    if [[ -n $ipv4 ]]; then
        ip="$ipv4"
    elif [[ -n $ipv6 ]]; then
        ip="$ipv6"
    else
        ip=""
        red "Failed to detect the public IP address of this VPS."
        exit 1
    fi
}

format_host_port(){
    local host="$1"
    local port_num="$2"
    if [[ $host == *:* && $host != \[*\] ]]; then
        echo "[${host}]:${port_num}"
    else
        echo "${host}:${port_num}"
    fi
}

check_ip(){
    local warpv6 warpv4
    warpv6=$(curl -s6m6 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | grep '^warp=' | cut -d= -f2)
    warpv4=$(curl -s4m6 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | grep '^warp=' | cut -d= -f2)
    if [[ $warpv4 =~ on|plus || $warpv6 =~ on|plus ]]; then
        wg-quick down wgcf >/dev/null 2>&1
        systemctl stop warp-go >/dev/null 2>&1
        realip
        systemctl start warp-go >/dev/null 2>&1
        wg-quick up wgcf >/dev/null 2>&1
    else
        realip
    fi
}

tune_kernel(){
    green "Applying kernel network optimizations (BBR + fq + 16 MB UDP/TCP buffers)..."

    mkdir -p /etc/modules-load.d /etc/sysctl.d >/dev/null 2>&1 || true
    echo "tcp_bbr" > /etc/modules-load.d/bbr.conf 2>/dev/null || true
    modprobe tcp_bbr >/dev/null 2>&1 || true

    local has_bbr=0
    if grep -qw "bbr" /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
        has_bbr=1
    else
        yellow "Kernel does not expose tcp_bbr (likely container/restricted kernel); skipping tcp_congestion_control."
    fi

    {
        echo "net.core.default_qdisc = fq"
        if [[ $has_bbr -eq 1 ]]; then
            echo "net.ipv4.tcp_congestion_control = bbr"
        fi
        echo "net.core.rmem_max = 16777216"
        echo "net.core.wmem_max = 16777216"
        echo "net.core.rmem_default = 2097152"
        echo "net.core.wmem_default = 2097152"
        echo "net.core.netdev_max_backlog = 16384"
        echo "net.ipv4.tcp_rmem = 4096 131072 16777216"
        echo "net.ipv4.tcp_wmem = 4096 65536 16777216"
        echo "net.ipv4.udp_rmem_min = 16384"
        echo "net.ipv4.udp_wmem_min = 16384"
        echo "net.ipv4.tcp_mtu_probing = 1"
        echo "net.ipv4.tcp_slow_start_after_idle = 0"
    } > /etc/sysctl.d/99-tuic-tuning.conf

    sysctl -p /etc/sysctl.d/99-tuic-tuning.conf >/dev/null 2>&1 || true

    if command -v tc >/dev/null 2>&1; then
        local default_iface=""
        default_iface=$(ip -4 route show default 2>/dev/null | awk '/default/ {for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
        if [[ -z $default_iface ]]; then
            default_iface=$(ip -6 route show default 2>/dev/null | awk '/default/ {for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
        fi
        if [[ -n $default_iface ]]; then
            tc qdisc replace dev "$default_iface" root fq >/dev/null 2>&1 || true
        fi
    fi
}

download_tuic_core(){
    local url="$1"
    local tmp_bin="/usr/local/bin/tuic.tmp"

    rm -f "$tmp_bin"
    if ! curl -fL --connect-timeout 15 --max-time 120 -o "$tmp_bin" "$url" && ! wget -O "$tmp_bin" "$url"; then
        rm -f "$tmp_bin"
        return 1
    fi
    if [[ ! -s $tmp_bin ]]; then
        rm -f "$tmp_bin"
        return 1
    fi
    chmod +x "$tmp_bin"
    if ! "$tmp_bin" -v >/dev/null 2>&1; then
        rm -f "$tmp_bin"
        return 1
    fi
    mv -f "$tmp_bin" /usr/local/bin/tuic
}

tuic_self_signed_cert(){
    cert_path="/root/tuic/selfsigned/cert.crt"
    key_path="/root/tuic/selfsigned/private.key"
    mkdir -p /root/tuic/selfsigned

    local openssl_conf="/root/tuic/selfsigned/openssl.cnf"
    local cert_cn="${ip:-localhost}"
    local alt_names=""
    local alt_index=1

    if [[ -z $ipv4 && $cert_cn != *:* ]] && validate_ip4 "$cert_cn"; then
        ipv4="$cert_cn"
    fi
    if [[ -z $ipv6 && $cert_cn == *:* ]] && validate_ip6 "$cert_cn"; then
        ipv6="$cert_cn"
    fi

    if [[ -n $ipv4 ]]; then
        alt_names+="IP.$alt_index = $ipv4"$'\n'
        ((alt_index++))
    fi
    if [[ -n $ipv6 && $ipv6 != "$ipv4" ]]; then
        alt_names+="IP.$alt_index = $ipv6"$'\n'
        ((alt_index++))
    fi
    if [[ -z $alt_names ]]; then
        alt_names="IP.1 = 127.0.0.1"$'\n'
    fi

    cat > "$openssl_conf" <<EOF
[ req ]
prompt = no
default_md = sha256
distinguished_name = dn
x509_extensions = v3_req

[ dn ]
CN = $cert_cn

[ v3_req ]
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = @alt_names

[ alt_names ]
$alt_names
EOF

    openssl ecparam -genkey -name prime256v1 -out "$key_path"
    openssl req -new -x509 -days 3650 -key "$key_path" -out "$cert_path" -config "$openssl_conf" -extensions v3_req

    if [[ ! -s $cert_path || ! -s $key_path ]]; then
        red "Failed to generate the local self-signed certificate."
        exit 1
    fi
    chmod 600 "$key_path"

    domain="$cert_cn"
}

tuic_cert(){
    insecure_flag=0
    green "TUIC certificate setup options:"
    echo ""
    echo -e " ${GREEN}1.${PLAIN} Automatic self-signed certificate ${YELLOW}(recommended for VPSs without a domain)${PLAIN}"
    echo -e " ${GREEN}2.${PLAIN} Bing self-signed certificate"
    echo -e " ${GREEN}3.${PLAIN} ACME certificate with a domain"
    echo -e " ${GREEN}4.${PLAIN} Custom certificate path"
    echo ""
    read -rp "Please choose an option [1-4] [1]: " certInput
    certInput=${certInput:-1}

    if [[ $certInput == 1 ]]; then
        tuic_self_signed_cert
        finaldomain="$domain"
        snidomain="$domain"
        insecure_flag=1
    elif [[ $certInput == 2 ]]; then
        cert_path="/root/bing/cert.crt"
        key_path="/root/bing/private.key"
        domain="www.bing.com"
        mkdir -p /root/bing

        openssl ecparam -genkey -name prime256v1 -out "$key_path"
        openssl req -new -x509 -days 36500 -key "$key_path" -out "$cert_path" -subj "/CN=www.bing.com"
        if [[ ! -s $cert_path || ! -s $key_path ]]; then
            red "Failed to generate the Bing self-signed certificate."
            exit 1
        fi
        chmod 600 "$key_path"

        finaldomain="$ip"
        snidomain="$domain"
        insecure_flag=1
    elif [[ $certInput == 3 ]]; then
        cert_path="/root/cert.crt"
        key_path="/root/private.key"
        if [[ -s /root/cert.crt && -s /root/private.key && -s /root/ca.log ]]; then
            domain=$(cat /root/ca.log)
            green "An existing certificate for domain $domain was found and will be reused."
        else
            check_ip

            read -rp "Enter the domain for the certificate: " domain
            if [[ -z $domain ]]; then
                yellow "No domain was entered. Falling back to a local self-signed certificate."
                tuic_self_signed_cert
                finaldomain="$domain"
                snidomain="$domain"
                insecure_flag=1
                return
            fi
            green "Entered domain: $domain" && sleep 1

            local domain_ips=""
            domain_ips=$(dig @8.8.8.8 +time=3 +short A "$domain" 2>/dev/null; dig @2001:4860:4860::8888 +time=3 +short AAAA "$domain" 2>/dev/null)

            local matched=0
            if [[ -n $ipv4 ]] && echo "$domain_ips" | grep -Fxq "$ipv4"; then
                matched=1
            fi
            if [[ -n $ipv6 ]] && echo "$domain_ips" | grep -Fxq "$ipv6"; then
                matched=1
            fi

            if [[ $matched -ne 1 ]]; then
                red "The IP resolved for $domain does not match this VPS ($ipv4 / $ipv6)."
                yellow "1. Make sure Cloudflare proxy (orange cloud) or any CDN is disabled (DNS only)."
                yellow "2. Verify the A/AAAA record points directly to this VPS."
                read -rp "Continue ACME issuance anyway? [y/N]: " forceChoice
                if [[ ! $forceChoice =~ ^[Yy]$ ]]; then
                    exit 1
                fi
            fi

            ${PACKAGE_INSTALL[int]} curl wget sudo socat openssl
            if [[ $SYSTEM == "CentOS" || $SYSTEM == "Fedora" ]]; then
                ${PACKAGE_INSTALL[int]} cronie
                systemctl start crond >/dev/null 2>&1 || true
                systemctl enable crond >/dev/null 2>&1 || true
            else
                ${PACKAGE_INSTALL[int]} cron
                systemctl start cron >/dev/null 2>&1 || true
                systemctl enable cron >/dev/null 2>&1 || true
            fi

            curl -fsSL https://get.acme.sh | sh -s email="$(date +%s%N | md5sum | cut -c 1-16)@gmail.com"
            bash ~/.acme.sh/acme.sh --upgrade --auto-upgrade
            bash ~/.acme.sh/acme.sh --set-default-ca --server letsencrypt
            if [[ -z $ipv4 && -n $ipv6 ]]; then
                bash ~/.acme.sh/acme.sh --issue -d "${domain}" --standalone -k ec-256 --listen-v6 --insecure
            else
                bash ~/.acme.sh/acme.sh --issue -d "${domain}" --standalone -k ec-256 --insecure
            fi
            bash ~/.acme.sh/acme.sh --install-cert -d "${domain}" --key-file /root/private.key --fullchain-file /root/cert.crt --ecc --reloadcmd "systemctl restart tuic >/dev/null 2>&1 || true"

            if [[ -s /root/cert.crt && -s /root/private.key ]]; then
                chmod 600 /root/private.key
                echo "$domain" > /root/ca.log
                sed -i '/acme\.sh --cron/d' /etc/crontab >/dev/null 2>&1 || true
                echo "0 0 * * * root bash /root/.acme.sh/acme.sh --cron -f >/dev/null 2>&1" >> /etc/crontab
                green "Certificate installation succeeded. Saved under /root/cert.crt and /root/private.key."
            else
                red "ACME certificate issuance failed. Check port 80 availability and DNS records, then retry."
                exit 1
            fi
        fi
        finaldomain="$domain"
        snidomain="$domain"
    elif [[ $certInput == 4 ]]; then
        read -rp "Enter the path to the certificate file (crt): " cert_path
        read -rp "Enter the path to the private key file (key): " key_path
        if [[ ! -s $cert_path || ! -s $key_path ]]; then
            red "Certificate or private key file does not exist or is empty."
            exit 1
        fi
        yellow "Certificate file path: $cert_path"
        yellow "Private key file path: $key_path"
        read -rp "Enter the certificate domain or IP [$ip]: " domain
        [[ -z $domain ]] && domain="$ip"
        yellow "Certificate identity: $domain"
        finaldomain="$domain"
        snidomain="$domain"
    else
        tuic_self_signed_cert
        finaldomain="$domain"
        snidomain="$domain"
        insecure_flag=1
    fi
}

is_udp_port_in_use(){
    local p="$1"
    ss -unlp 2>/dev/null | awk 'NR>1 {print $5}' | sed 's/.*://g' | grep -Fxq "$p"
}

tuic_port(){
    while true; do
        read -rp "Set the TUIC port [1-65535] (press Enter to choose a random port): " port
        [[ -z $port ]] && port=$(shuf -i 2000-65535 -n 1)
        if [[ ! $port =~ ^[0-9]+$ ]] || (( port < 1 || port > 65535 )); then
            red "Invalid port: $port. Please enter a number between 1 and 65535."
            continue
        fi
        if is_udp_port_in_use "$port"; then
            echo -e "${RED} $port ${PLAIN} is already in use by another UDP process. Please choose another port."
            continue
        fi
        break
    done
    yellow "The TUIC port will be: $port"
}

write_tuic_systemd(){
    cat << 'EOF' > /etc/systemd/system/tuic.service
[Unit]
Description=tuic Service
Documentation=https://github.com/eviau512/tuic-script
After=network-online.target
Wants=network-online.target

[Service]
User=root
ExecStart=/usr/local/bin/tuic -c /etc/tuic/tuic.json
Restart=on-failure
RestartSec=10
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
}

remind_firewall(){
    local p="$1"
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi "Status: active"; then
        if ! ufw status 2>/dev/null | grep -E -q "\b${p}(/udp)?\b.*ALLOW"; then
            yellow "UFW firewall is active and port $p/udp may not be open. Allow it with:"
            yellow "  ufw allow ${p}/udp"
        fi
    fi
}

build_v4_urls(){
    local p="$1"
    local tok="$2"
    local fdom="$3"
    local sni="$4"
    local insec="$5"
    local hp=""
    local extra="sni=${sni}&alpn=h3&congestion_controller=bbr&udp_relay_mode=native"
    [[ $insec -eq 1 ]] && extra="${extra}&allow_insecure=1"

    hp=$(format_host_port "$fdom" "$p")
    echo "tuic://${hp}?password=${tok}&${extra}#tuic-v4"
    if [[ $insec -eq 1 && -n $ipv4 && -n $ipv6 && $fdom == "$ipv4" ]]; then
        hp=$(format_host_port "$ipv6" "$p")
        echo "tuic://${hp}?password=${tok}&${extra}#tuic-v4-ipv6"
    fi
}

build_v5_urls(){
    local p="$1"
    local id="$2"
    local pw="$3"
    local fdom="$4"
    local sni="$5"
    local insec="$6"
    local hp=""
    local extra="congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=${sni}"
    [[ $insec -eq 1 ]] && extra="${extra}&allow_insecure=1"

    hp=$(format_host_port "$fdom" "$p")
    echo "tuic://${id}:${pw}@${hp}?${extra}#tuicv5"
    if [[ $insec -eq 1 && -n $ipv4 && -n $ipv6 && $fdom == "$ipv4" ]]; then
        hp=$(format_host_port "$ipv6" "$p")
        echo "tuic://${id}:${pw}@${hp}?${extra}#tuicv5-ipv6"
    fi
}

inst_tuv4(){
    install_base_deps
    check_ip

    if ! download_tuic_core "https://gitlab.com/Misaka-blog/tuic-script/-/raw/main/files/tuic-latest-linux-$(archAffix)"; then
        red "TUIC V4 core installation failed."
        exit 1
    fi

    tuic_cert
    tuic_port

    read -rp "Set the TUIC token (press Enter to generate a random value): " token
    [[ -z $token ]] && token=$(date +%s%N | md5sum | cut -c 1-8)

    tune_kernel
    green "Configuring TUIC V4..."

    mkdir -p /etc/tuic /root/tuic
    cat << EOF > /etc/tuic/tuic.json
{
    "port": $port,
    "token": ["$token"],
    "certificate": "$cert_path",
    "private_key": "$key_path",
    "ip": "::",
    "congestion_controller": "bbr",
    "alpn": ["h3"]
}
EOF
    chmod 600 /etc/tuic/tuic.json

    cat << EOF > /root/tuic/tuic-client.json
{
    "relay": {
        "server": "$finaldomain",
        "port": $port,
        "token": "$token",
        "ip": "$ip",
        "congestion_controller": "bbr",
        "udp_relay_mode": "native",
        "alpn": ["h3"],
        "disable_sni": false,
        "reduce_rtt": true,
        "max_udp_relay_packet_size": 1500
    },
    "local": {
        "port": 6080,
        "ip": "127.0.0.1"
    },
    "log_level": "off"
}
EOF
    cat << EOF > /root/tuic/tuic.txt
Sagernet and Shadowrocket configuration notes (all items are required):
{
    Server address: $finaldomain
    Server port: $port
    Token: $token
    SNI: $snidomain
    ALPN: h3
    UDP relay: enabled
    UDP relay mode: native
    Congestion control: bbr
    Skip server certificate verification: $( [[ $insecure_flag -eq 1 ]] && echo "enabled" || echo "disabled" )
}
EOF
    cat << EOF > /root/tuic/clash-meta.yaml
mixed-port: 7890
external-controller: 127.0.0.1:9090
allow-lan: false
mode: rule
log-level: debug
ipv6: true
dns:
  enable: true
  listen: 0.0.0.0:53
  enhanced-mode: fake-ip
  nameserver:
    - 8.8.8.8
    - 1.1.1.1
    - 114.114.114.114

proxies:
  - name: Misaka-tuicV4
    server: $finaldomain
    port: $port
    type: tuic
    token: $token
    ip: $ip
    alpn: [h3]
    disable-sni: true
    reduce-rtt: true
    request-timeout: 8000
    udp-relay-mode: native
    congestion-controller: bbr
    skip-cert-verify: $( [[ $insecure_flag -eq 1 ]] && echo "true" || echo "false" )
    sni: $snidomain

proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - Misaka-tuicV4

rules:
  - GEOIP,CN,DIRECT
  - MATCH,Proxy
EOF

    {
        build_v4_urls "$port" "$token" "$finaldomain" "$snidomain" "$insecure_flag"
        echo
        echo "TLS certificate (PEM):"
        cat "$cert_path"
        echo
    } > /root/tuic/url.txt

    write_tuic_systemd
    systemctl daemon-reload
    systemctl enable tuic
    systemctl start tuic

    if systemctl is-active --quiet tuic && [[ -f /etc/tuic/tuic.json ]]; then
        green "TUIC V4 service started successfully."
    else
        red "TUIC service failed to start. Run 'systemctl status tuic' and 'journalctl -u tuic -n 20', then retry."
        exit 1
    fi

    remind_firewall "$port"
    showconf
}

unst_tuv4(){
    systemctl stop tuic >/dev/null 2>&1 || true
    systemctl disable tuic >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/tuic.service /root/tuic.sh
    rm -rf /usr/local/bin/tuic /etc/tuic /root/tuic
    systemctl daemon-reload

    green "TUIC V4 has been completely uninstalled."
    yellow "Note: System-wide kernel tuning in /etc/sysctl.d/99-tuic-tuning.conf was preserved (remove manually if unwanted)."
}

inst_tuv5(){
    if [[ $(tuic -v 2>/dev/null) == "0.8.5" ]]; then
        red "TUIC V4 is already installed. Please uninstall it before installing TUIC V5."
        exit 1
    fi

    if [[ -f "${TUIC_CONF_DIR}/tuic.json" ]] && ! grep -q '"token"' "${TUIC_CONF_DIR}/tuic.json"; then
        yellow "Existing TUIC V5 configuration detected at ${TUIC_CONF_DIR}/tuic.json."
        echo -e " ${GREEN}1.${PLAIN} Migrate & optimize existing TUIC V5 configuration in place (Recommended)"
        echo -e " ${GREEN}2.${PLAIN} Fresh install (overwrite existing configuration)"
        echo -e " ${GREEN}0.${PLAIN} Cancel"
        echo ""
        read -rp "Please choose an option [0-2] [1]: " existChoice
        existChoice=${existChoice:-1}
        case $existChoice in
            1 ) migrate_existing_tuic_v5; return 0 ;;
            2 ) ;;
            * ) exit 0 ;;
        esac
    fi

    install_base_deps
    check_ip

    if ! download_tuic_core "https://gitlab.com/Misaka-blog/tuic-script/-/raw/main/files/tuic-server-latest-linux-$(archAffix)"; then
        red "TUIC V5 core installation failed."
        exit 1
    fi

    tuic_cert
    tuic_port

    read -rp "Set the TUIC UUID (press Enter to generate a random UUID): " uuid
    [[ -z $uuid ]] && uuid=$(cat /proc/sys/kernel/random/uuid)
    yellow "The TUIC UUID will be: $uuid"

    read -rp "Set the TUIC password (press Enter to generate a random value): " passwd
    [[ -z $passwd ]] && passwd=$(date +%s%N | md5sum | cut -c 1-8)
    yellow "The TUIC password will be: $passwd"

    tune_kernel
    green "Configuring TUIC V5..."

    mkdir -p "${TUIC_CONF_DIR}" "${TUIC_CLIENT_DIR}"
    cat << EOF > "${TUIC_CONF_DIR}/tuic.json"
{
    "server": "[::]:$port",
    "users": {
        "$uuid": "$passwd"
    },
    "certificate": "$cert_path",
    "private_key": "$key_path",
    "congestion_control": "bbr",
    "alpn": ["h3"],
    "zero_rtt_handshake": true,
    "dual_stack": true,
    "udp_relay_ipv6": true,
    "max_idle_time": "20s",
    "gc_interval": "3s",
    "gc_lifetime": "15s",
    "max_external_packet_size": 1500,
    "send_window": 16777216,
    "receive_window": 16777216,
    "log_level": "warn"
}
EOF
    chmod 600 "${TUIC_CONF_DIR}/tuic.json"

    write_v5_client_configs "$port" "$uuid" "$passwd" "$finaldomain" "$snidomain" "$cert_path" "$insecure_flag"

    write_tuic_systemd
    systemctl daemon-reload
    systemctl enable tuic
    systemctl start tuic

    if systemctl is-active --quiet tuic && [[ -f "${TUIC_CONF_DIR}/tuic.json" ]]; then
        green "TUIC V5 service started successfully."
    else
        red "TUIC service failed to start. Run 'systemctl status tuic' and 'journalctl -u tuic -n 20', then retry."
        exit 1
    fi

    remind_firewall "$port"
    [[ ${TUIC_QUIET:-0} -eq 1 ]] || showconf
}

write_v5_client_configs(){
    local p="$1"
    local id="$2"
    local pw="$3"
    local fdom="$4"
    local sni="$5"
    local certp="$6"
    local insec="$7"

    mkdir -p "${TUIC_CLIENT_DIR}"
    local client_server
    client_server=$(format_host_port "$fdom" "$p")

    cat << EOF > "${TUIC_CLIENT_DIR}/tuic-client.json"
{
    "relay": {
        "server": "$client_server",
        "uuid": "$id",
        "password": "$pw",
        "ip": "$ip",
        "congestion_control": "bbr",
        "udp_relay_mode": "native",
        "zero_rtt_handshake": true,
        "alpn": ["h3"]
    },
    "local": {
        "server": "127.0.0.1:6080"
    },
    "log_level": "warn"
}
EOF
    cat << EOF > "${TUIC_CLIENT_DIR}/tuic.txt"
Sagernet, Nekobox, and Shadowrocket configuration notes (all items are required):
{
    Server address: $fdom
    Server port: $p
    UUID: $id
    Password: $pw
    SNI: $sni
    ALPN: h3
    UDP relay: enabled
    UDP relay mode: native
    0-RTT handshake: enabled
    Congestion control: bbr
    Skip server certificate verification: $( [[ $insec -eq 1 ]] && echo "enabled" || echo "disabled" )
}
EOF
    cat << EOF > "${TUIC_CLIENT_DIR}/clash-meta.yaml"
mixed-port: 7890
external-controller: 127.0.0.1:9090
allow-lan: false
mode: rule
log-level: debug
ipv6: true
dns:
  enable: true
  listen: 0.0.0.0:53
  enhanced-mode: fake-ip
  nameserver:
    - 8.8.8.8
    - 1.1.1.1
    - 114.114.114.114

proxies:
  - name: Misaka-tuicV5
    server: $fdom
    port: $p
    type: tuic
    uuid: $id
    password: $pw
    ip: $ip
    alpn: [h3]
    disable-sni: true
    reduce-rtt: true
    request-timeout: 8000
    udp-relay-mode: native
    congestion-controller: bbr
    skip-cert-verify: $( [[ $insec -eq 1 ]] && echo "true" || echo "false" )
    sni: $sni

proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - Misaka-tuicV5

rules:
  - GEOIP,CN,DIRECT
  - MATCH,Proxy
EOF

    {
        build_v5_urls "$p" "$id" "$pw" "$fdom" "$sni" "$insec"
        if [[ -s $certp ]]; then
            echo
            echo "TLS certificate (PEM):"
            cat "$certp"
            echo
        fi
    } > "${TUIC_CLIENT_DIR}/url.txt"

    chmod 600 "${TUIC_CLIENT_DIR}/tuic-client.json" "${TUIC_CLIENT_DIR}/tuic.txt" "${TUIC_CLIENT_DIR}/clash-meta.yaml" "${TUIC_CLIENT_DIR}/url.txt"
}

unst_tuv5(){
    systemctl stop tuic >/dev/null 2>&1 || true
    systemctl disable tuic >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/tuic.service /root/tuic.sh
    rm -rf /usr/local/bin/tuic /etc/tuic /root/tuic
    systemctl daemon-reload

    green "TUIC V5 has been completely uninstalled."
    yellow "Note: System-wide kernel tuning in /etc/sysctl.d/99-tuic-tuning.conf was preserved (remove manually if unwanted)."
}

patch_tuic_v5_server_json(){
    local srv_json="$1"
    TUIC_SRV_JSON="$srv_json" python3 - << 'PYEOF'
import json
import os

path = os.environ["TUIC_SRV_JSON"]
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)

data.setdefault("congestion_control", "bbr")
data.setdefault("alpn", ["h3"])
data.setdefault("log_level", "warn")
data["zero_rtt_handshake"] = True
data["dual_stack"] = True
data["udp_relay_ipv6"] = True
data["max_idle_time"] = "20s"
data["gc_interval"] = "3s"
data["gc_lifetime"] = "15s"
data["max_external_packet_size"] = 1500
data["send_window"] = 16777216
data["receive_window"] = 16777216

tmp = path + ".tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=4, ensure_ascii=False)
    f.write("\n")
os.replace(tmp, path)
PYEOF
}

detect_existing_cert_meta(){
    local certp="$1"
    local fallback_ip="$2"
    local cn=""
    if [[ -s $certp ]] && command -v openssl >/dev/null 2>&1; then
        cn=$(openssl x509 -in "$certp" -noout -subject -nameopt RFC2253 2>/dev/null | sed -nE 's/.*CN=([^,]+).*/\1/p' | head -n 1)
    fi

    if [[ $certp == "/root/tuic/selfsigned/cert.crt" ]]; then
        insecure_flag=1
        finaldomain="$fallback_ip"
        snidomain="${cn:-$fallback_ip}"
    elif [[ $certp == "/root/bing/cert.crt" ]]; then
        insecure_flag=1
        finaldomain="$fallback_ip"
        snidomain="www.bing.com"
    elif [[ $certp == "/root/cert.crt" && -s /root/ca.log ]]; then
        insecure_flag=0
        finaldomain=$(tr -d '[:space:]' < /root/ca.log)
        snidomain="$finaldomain"
    else
        insecure_flag=0
        finaldomain="${cn:-$fallback_ip}"
        snidomain="${cn:-$fallback_ip}"
    fi
}

migrate_existing_tuic_v5(){
    local srv_json="${TUIC_CONF_DIR}/tuic.json"
    if [[ ! -f $srv_json ]]; then
        red "Configuration file $srv_json not found. Install TUIC first."
        exit 1
    fi

    if ! command -v python3 >/dev/null 2>&1; then
        red "python3 is required to safely migrate and patch $srv_json in place."
        exit 1
    fi

    check_ip
    tune_kernel

    if [[ $(tuic -v 2>/dev/null) == "0.8.5" ]] || grep -q '"token"' "$srv_json"; then
        yellow "TUIC V4 detected; kernel buffers and BBR were applied. Skipping V5-only tuic.json fields."
        systemctl restart tuic >/dev/null 2>&1 || true
        return 0
    fi

    local meta
    meta=$(TUIC_SRV_JSON="$srv_json" python3 - << 'PYEOF'
import json, os
with open(os.environ["TUIC_SRV_JSON"], "r", encoding="utf-8") as f:
    d = json.load(f)
s = d.get("server", "")
p = s.rsplit(":", 1)[-1] if ":" in s else ""
u = d.get("users", {})
uid = next(iter(u.keys()), "")
pw = u.get(uid, "")
cert = d.get("certificate", "")
key = d.get("private_key", "")
print(f"{p}\t{uid}\t{pw}\t{cert}\t{key}")
PYEOF
)
    local cur_port cur_uuid cur_pass cur_cert cur_key
    IFS=$'\t' read -r cur_port cur_uuid cur_pass cur_cert cur_key <<< "$meta"

    if [[ -z $cur_port || -z $cur_uuid || -z $cur_pass ]]; then
        red "Could not parse existing port/users from $srv_json."
        exit 1
    fi

    cp -p "$srv_json" "${srv_json}.bak"
    patch_tuic_v5_server_json "$srv_json"
    [[ -f $cur_key ]] && chmod 600 "$cur_key"

    detect_existing_cert_meta "$cur_cert" "$ip"
    write_v5_client_configs "$cur_port" "$cur_uuid" "$cur_pass" "$finaldomain" "$snidomain" "$cur_cert" "$insecure_flag"

    write_tuic_systemd
    systemctl daemon-reload
    systemctl enable tuic >/dev/null 2>&1 || true
    systemctl restart tuic

    if systemctl is-active --quiet tuic; then
        green "Existing TUIC V5 config migrated and optimized in place (port, users, and TLS certs preserved)."
    else
        red "TUIC failed to restart after migration; restoring backup."
        cp -p "${srv_json}.bak" "$srv_json"
        systemctl restart tuic || true
        exit 1
    fi

    remind_firewall "$cur_port"
    [[ ${TUIC_QUIET:-0} -eq 1 ]] || showconf
}

tune_existing_tuic_v5(){
    migrate_existing_tuic_v5
}

starttuic(){
    systemctl start tuic
    systemctl enable tuic >/dev/null 2>&1
}

stoptuic(){
    systemctl stop tuic
    systemctl disable tuic >/dev/null 2>&1
}

tuicswitch(){
    yellow "Choose the action you want:"
    echo ""
    echo -e " ${GREEN}1.${PLAIN} Start TUIC"
    echo -e " ${GREEN}2.${PLAIN} Stop TUIC"
    echo -e " ${GREEN}3.${PLAIN} Restart TUIC"
    echo ""
    read -rp "Please choose an option [1-3]: " switchInput
    case $switchInput in
        1 ) starttuic ;;
        2 ) stoptuic ;;
        3 ) stoptuic && starttuic ;;
        * ) exit 1 ;;
    esac
}

require_tuic_config(){
    if [[ ! -f "${TUIC_CONF_DIR}/tuic.json" ]]; then
        red "Configuration file ${TUIC_CONF_DIR}/tuic.json not found. Install TUIC first."
        exit 1
    fi
}

extract_tuic_v5_creds(){
    local srv_json="${TUIC_CONF_DIR}/tuic.json"
    if command -v python3 >/dev/null 2>&1; then
        TUIC_SRV_JSON="$srv_json" python3 - << 'PYEOF'
import json, os
with open(os.environ["TUIC_SRV_JSON"], "r", encoding="utf-8") as f:
    d = json.load(f)
u = d.get("users", {})
k = next(iter(u.keys()), "")
v = u.get(k, "")
s = d.get("server", "")
p = s.rsplit(":", 1)[-1] if ":" in s else ""
print(f"{p}\t{k}\t{v}")
PYEOF
    else
        local p k v
        p=$(grep -m1 '"server"' "$srv_json" | sed -E 's/.*:([0-9]+)".*/\1/')
        k=$(awk '/"users"/{f=1;next} f && /:/{gsub(/[",: ]/,"",$1); print $1; exit}' "$srv_json")
        v=$(awk '/"users"/{f=1;next} f && /:/{gsub(/[", ]/,"",$2); print $2; exit}' "$srv_json")
        echo "${p}"$'\t'"${k}"$'\t'"${v}"
    fi
}

update_json_port(){
    local mode="$1" old_p="$2" new_p="$3"
    local srv_json="${TUIC_CONF_DIR}/tuic.json"
    local cli_json="${TUIC_CLIENT_DIR}/tuic-client.json"
    local txt_file="${TUIC_CLIENT_DIR}/tuic.txt"
    local yaml_file="${TUIC_CLIENT_DIR}/clash-meta.yaml"
    local url_file="${TUIC_CLIENT_DIR}/url.txt"

    if command -v python3 >/dev/null 2>&1; then
        TUIC_MODE="$mode" TUIC_NEW="$new_p" TUIC_SRV_JSON="$srv_json" TUIC_CLI_JSON="$cli_json" python3 - << 'PYEOF'
import json, os

mode = os.environ["TUIC_MODE"]
new_p = int(os.environ["TUIC_NEW"])
srv_json = os.environ["TUIC_SRV_JSON"]
cli_json = os.environ["TUIC_CLI_JSON"]

with open(srv_json, "r", encoding="utf-8") as f:
    d = json.load(f)
if mode == "v4":
    d["port"] = new_p
else:
    srv = d.get("server", "[::]:443")
    host = srv.rsplit(":", 1)[0] if ":" in srv else "[::]"
    d["server"] = f"{host}:{new_p}"
with open(srv_json, "w", encoding="utf-8") as f:
    json.dump(d, f, indent=4, ensure_ascii=False)
    f.write("\n")

if os.path.isfile(cli_json):
    with open(cli_json, "r", encoding="utf-8") as f:
        c = json.load(f)
    r = c.get("relay", {})
    if mode == "v4":
        r["port"] = new_p
    else:
        srv = r.get("server", "")
        host = srv.rsplit(":", 1)[0] if ":" in srv else srv
        r["server"] = f"{host}:{new_p}"
    with open(cli_json, "w", encoding="utf-8") as f:
        json.dump(c, f, indent=4, ensure_ascii=False)
        f.write("\n")
PYEOF
    else
        if [[ $mode == "v4" ]]; then
            sed -i -E "s/(\"port\"[[:space:]]*:[[:space:]]*)${old_p}([,[:space:]]|$)/\1${new_p}\2/" "$srv_json"
            [[ -f $cli_json ]] && sed -i -E "s/(\"port\"[[:space:]]*:[[:space:]]*)${old_p}([,[:space:]]|$)/\1${new_p}\2/" "$cli_json"
        else
            sed -i -E "/\"server\"/s/:${old_p}\"/:${new_p}\"/" "$srv_json"
            [[ -f $cli_json ]] && sed -i -E "/\"server\"/s/:${old_p}\"/:${new_p}\"/" "$cli_json"
        fi
    fi

    [[ -f $txt_file ]] && sed -i -E "s/(Server port:[[:space:]]*)${old_p}$/\1${new_p}/" "$txt_file"
    [[ -f $yaml_file ]] && sed -i -E "s/^([[:space:]]*port:[[:space:]]*)${old_p}$/\1${new_p}/" "$yaml_file"
    [[ -f $url_file ]] && sed -i -E "s/:${old_p}\?/:${new_p}?/g" "$url_file"
}

update_v5_credential(){
    local field="$1" old_val="$2" new_val="$3"
    local srv_json="${TUIC_CONF_DIR}/tuic.json"
    local cli_json="${TUIC_CLIENT_DIR}/tuic-client.json"
    local txt_file="${TUIC_CLIENT_DIR}/tuic.txt"
    local yaml_file="${TUIC_CLIENT_DIR}/clash-meta.yaml"
    local url_file="${TUIC_CLIENT_DIR}/url.txt"

    if command -v python3 >/dev/null 2>&1; then
        TUIC_FIELD="$field" TUIC_OLD="$old_val" TUIC_NEW="$new_val" TUIC_SRV_JSON="$srv_json" TUIC_CLI_JSON="$cli_json" python3 - << 'PYEOF'
import json, os

field = os.environ["TUIC_FIELD"]
old_v = os.environ["TUIC_OLD"]
new_v = os.environ["TUIC_NEW"]
srv_json = os.environ["TUIC_SRV_JSON"]
cli_json = os.environ["TUIC_CLI_JSON"]

with open(srv_json, "r", encoding="utf-8") as f:
    d = json.load(f)
users = d.get("users", {})
if field == "uuid":
    pw = users.pop(old_v, next(iter(users.values()), ""))
    d["users"] = {new_v: pw}
else:
    uid = next(iter(users.keys()), "")
    if uid:
        users[uid] = new_v
with open(srv_json, "w", encoding="utf-8") as f:
    json.dump(d, f, indent=4, ensure_ascii=False)
    f.write("\n")

if os.path.isfile(cli_json):
    with open(cli_json, "r", encoding="utf-8") as f:
        c = json.load(f)
    if "relay" in c and isinstance(c["relay"], dict):
        c["relay"][field] = new_v
    with open(cli_json, "w", encoding="utf-8") as f:
        json.dump(c, f, indent=4, ensure_ascii=False)
        f.write("\n")
PYEOF
    else
        sed -i "s/${old_val}/${new_val}/g" "$srv_json"
        [[ -f $cli_json ]] && sed -i "s/${old_val}/${new_val}/g" "$cli_json"
    fi

    if [[ $field == "uuid" ]]; then
        [[ -f $txt_file ]] && sed -i -E "s/(UUID:[[:space:]]*).*$/\1${new_val}/" "$txt_file"
        [[ -f $yaml_file ]] && sed -i -E "s/^([[:space:]]*uuid:[[:space:]]*).*$/\1${new_val}/" "$yaml_file"
        [[ -f $url_file ]] && sed -i "s|tuic://${old_val}:|tuic://${new_val}:|g" "$url_file"
    else
        [[ -f $txt_file ]] && sed -i -E "s/(Password:[[:space:]]*).*$/\1${new_val}/" "$txt_file"
        [[ -f $yaml_file ]] && sed -i -E "s/^([[:space:]]*password:[[:space:]]*).*$/\1${new_val}/" "$yaml_file"
        [[ -f $url_file ]] && sed -i "s|:${old_val}@|:${new_val}@|g" "$url_file"
    fi
}

changeport(){
    require_tuic_config

    local srv_json="${TUIC_CONF_DIR}/tuic.json"
    local mode="v5"
    local oldport=""
    if [[ $(tuic -v 2>/dev/null) == "0.8.5" ]] || grep -q '"token"' "$srv_json"; then
        mode="v4"
        oldport=$(grep -m1 '"port"' "$srv_json" | sed -E 's/.*"port"[[:space:]]*:[[:space:]]*([0-9]+).*/\1/')
    else
        oldport=$(extract_tuic_v5_creds | cut -f1)
    fi

    if [[ -z $oldport ]]; then
        red "Could not read existing port from $srv_json."
        exit 1
    fi

    tuic_port
    update_json_port "$mode" "$oldport" "$port"

    stoptuic && starttuic
    remind_firewall "$port"

    green "The TUIC node port has been updated to: $port"
    yellow "Please update the client configuration manually to use the node."
    showconf
}

changetoken(){
    require_tuic_config
    local srv_json="${TUIC_CONF_DIR}/tuic.json"
    local cli_json="${TUIC_CLIENT_DIR}/tuic-client.json"
    local txt_file="${TUIC_CLIENT_DIR}/tuic.txt"
    local yaml_file="${TUIC_CLIENT_DIR}/clash-meta.yaml"
    local url_file="${TUIC_CLIENT_DIR}/url.txt"
    local oldtoken=""
    if command -v python3 >/dev/null 2>&1; then
        oldtoken=$(TUIC_SRV_JSON="$srv_json" python3 - << 'PYEOF'
import json, os
with open(os.environ["TUIC_SRV_JSON"], "r", encoding="utf-8") as f:
    d = json.load(f)
t = d.get("token", [])
print(t[0] if isinstance(t, list) and t else "")
PYEOF
)
    else
        oldtoken=$(grep -m1 '"token"' "$srv_json" | sed -E 's/.*\["([^"]+)"\].*/\1/')
    fi

    if [[ -z $oldtoken ]]; then
        red "Could not read existing token from $srv_json."
        exit 1
    fi

    read -rp "Set the TUIC token (press Enter to generate a random value): " token
    [[ -z $token ]] && token=$(date +%s%N | md5sum | cut -c 1-8)

    if command -v python3 >/dev/null 2>&1; then
        TUIC_TOK="$token" TUIC_SRV_JSON="$srv_json" TUIC_CLI_JSON="$cli_json" python3 - << 'PYEOF'
import json, os
tok = os.environ["TUIC_TOK"]
srv_json = os.environ["TUIC_SRV_JSON"]
cli_json = os.environ["TUIC_CLI_JSON"]
with open(srv_json, "r", encoding="utf-8") as f:
    d = json.load(f)
d["token"] = [tok]
with open(srv_json, "w", encoding="utf-8") as f:
    json.dump(d, f, indent=4, ensure_ascii=False)
    f.write("\n")
if os.path.isfile(cli_json):
    with open(cli_json, "r", encoding="utf-8") as f:
        c = json.load(f)
    if "relay" in c and isinstance(c["relay"], dict):
        c["relay"]["token"] = tok
    with open(cli_json, "w", encoding="utf-8") as f:
        json.dump(c, f, indent=4, ensure_ascii=False)
        f.write("\n")
PYEOF
    else
        sed -i "s/\"$oldtoken\"/\"$token\"/g" "$srv_json"
        [[ -f $cli_json ]] && sed -i -E "s/(\"token\"[[:space:]]*:[[:space:]]*\")[^\"]+(\")/\1${token}\2/" "$cli_json"
    fi

    [[ -f $txt_file ]] && sed -i -E "s/(Token:[[:space:]]*).*$/\1${token}/" "$txt_file"
    [[ -f $yaml_file ]] && sed -i -E "s/^([[:space:]]*token:[[:space:]]*).*$/\1${token}/" "$yaml_file"
    [[ -f $url_file ]] && sed -i "s/password=${oldtoken}/password=${token}/g" "$url_file"

    stoptuic && starttuic

    green "The TUIC node token has been updated to: $token"
    yellow "Please update the client configuration manually to use the node."
    showconf
}

changeuuid(){
    require_tuic_config
    local olduuid=""
    olduuid=$(extract_tuic_v5_creds | cut -f2)

    if [[ -z $olduuid ]]; then
        red "Could not read existing UUID from /etc/tuic/tuic.json."
        exit 1
    fi

    read -rp "Set the TUIC UUID (press Enter to generate a random UUID): " uuid
    [[ -z $uuid ]] && uuid=$(cat /proc/sys/kernel/random/uuid)

    update_v5_credential "uuid" "$olduuid" "$uuid"

    stoptuic && starttuic

    green "The TUIC node UUID has been updated to: $uuid"
    yellow "Please update the client configuration manually to use the node."
    showconf
}

changepasswd(){
    require_tuic_config
    local oldpasswd=""
    oldpasswd=$(extract_tuic_v5_creds | cut -f3)

    if [[ -z $oldpasswd ]]; then
        red "Could not read existing password from /etc/tuic/tuic.json."
        exit 1
    fi

    read -rp "Set the TUIC password (press Enter to generate a random value): " passwd
    [[ -z $passwd ]] && passwd=$(date +%s%N | md5sum | cut -c 1-8)

    update_v5_credential "password" "$oldpasswd" "$passwd"

    stoptuic && starttuic

    green "The TUIC node password has been updated to: $passwd"
    yellow "Please update the client configuration manually to use the node."
    showconf
}

changeconf(){
    if [[ $(tuic -v 2>/dev/null) == "0.8.5" ]]; then
        green "TUIC V4 configuration options:"
        echo -e " ${GREEN}1.${PLAIN} Change port"
        echo -e " ${GREEN}2.${PLAIN} Change token"
        echo ""
        read -rp "Please choose an option [1-2]: " confAnswer
        case $confAnswer in
            1 ) changeport ;;
            2 ) changetoken ;;
            * ) exit 1 ;;
        esac
    else
        green "TUIC V5 configuration options:"
        echo -e " ${GREEN}1.${PLAIN} Change port"
        echo -e " ${GREEN}2.${PLAIN} Change UUID"
        echo -e " ${GREEN}3.${PLAIN} Change password"
        echo ""
        read -rp "Please choose an option [1-3]: " confAnswer
        case $confAnswer in
            1 ) changeport ;;
            2 ) changeuuid ;;
            3 ) changepasswd ;;
            * ) exit 1 ;;
        esac
    fi
}

showconf(){
    if [[ -f "${TUIC_CLIENT_DIR}/tuic-client.json" ]]; then
        yellow "The tuic-client.json configuration is shown below and has been saved to ${TUIC_CLIENT_DIR}/tuic-client.json."
        red "$(cat "${TUIC_CLIENT_DIR}/tuic-client.json")"
    fi
    if [[ -f "${TUIC_CLIENT_DIR}/clash-meta.yaml" ]]; then
        yellow "The Clash Meta client configuration has been saved to ${TUIC_CLIENT_DIR}/clash-meta.yaml."
    fi
    if [[ -f "${TUIC_CLIENT_DIR}/tuic.txt" ]]; then
        yellow "The TUIC node configuration in plain text is shown below and has been saved to ${TUIC_CLIENT_DIR}/tuic.txt."
        red "$(cat "${TUIC_CLIENT_DIR}/tuic.txt")"
    fi
    if [[ -f "${TUIC_CLIENT_DIR}/url.txt" ]]; then
        yellow "The TUIC node link is shown below and has been saved to ${TUIC_CLIENT_DIR}/url.txt."
        red "$(cat "${TUIC_CLIENT_DIR}/url.txt")"
    fi
}

menu() {
    init_env
    clear
    echo "#############################################################"
    echo -e "#               ${RED}TUIC One-Click Install Script${PLAIN}               #"
    echo -e "# ${GREEN}Author${PLAIN}: MisakaNo                                          #"
    echo -e "# ${GREEN}Translate, Cert & Optimization${PLAIN}: Eviau512                  #"
    echo -e "# ${GREEN}Blog${PLAIN}: https://blog.misaka.cyou                            #"
    echo -e "# ${GREEN}GitHub project${PLAIN}: https://github.com/Misaka-blog            #"
    echo -e "# ${GREEN}GitLab project${PLAIN}: https://gitlab.com/Misaka-blog            #"
    echo -e "# ${GREEN}Telegram channel${PLAIN}: https://t.me/misakanocchannel           #"
    echo -e "# ${GREEN}Telegram group${PLAIN}: https://t.me/misakanoc                    #"
    echo -e "# ${GREEN}YouTube channel${PLAIN}: https://www.youtube.com/@misaka-blog     #"
    echo "#############################################################"
    echo ""
    echo -e " ${GREEN}1.${PLAIN} Install TUIC V4"
    echo -e " ${GREEN}2.${PLAIN} ${RED}Uninstall TUIC V4${PLAIN}"
    echo " -------------"
    echo -e " ${GREEN}3.${PLAIN} Install TUIC V5"
    echo -e " ${GREEN}4.${PLAIN} ${RED}Uninstall TUIC V5${PLAIN}"
    echo " -------------"
    echo -e " ${GREEN}5.${PLAIN} Stop, start, or restart TUIC"
    echo -e " ${GREEN}6.${PLAIN} Modify TUIC configuration"
    echo -e " ${GREEN}7.${PLAIN} Show TUIC configuration files"
    echo -e " ${GREEN}8.${PLAIN} Optimize / migrate existing TUIC V5 & kernel (BBR + 16MB buffers)"
    echo " -------------"
    echo -e " ${GREEN}0.${PLAIN} Exit the script"
    echo ""
    read -rp "Please choose an option [0-8]: " menuInput
    case $menuInput in
        1 ) inst_tuv4 ;;
        2 ) unst_tuv4 ;;
        3 ) inst_tuv5 ;;
        4 ) unst_tuv5 ;;
        5 ) tuicswitch ;;
        6 ) changeconf ;;
        7 ) showconf ;;
        8 ) migrate_existing_tuic_v5 ;;
        * ) exit 1 ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    run_migrate=0
    for arg in "$@"; do
        case "$arg" in
            --migrate | --tune ) run_migrate=1 ;;
            --quiet | -q ) TUIC_QUIET=1 ;;
        esac
    done
    if [[ $run_migrate -eq 1 ]]; then
        init_env
        migrate_existing_tuic_v5
    else
        menu
    fi
fi
