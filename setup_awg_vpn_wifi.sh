#!/bin/sh
set -eu

# OpenWrt AmneziaWG split-tunnel bootstrap:
# - awg0 uplink from Amnezia config
# - dedicated Wi-Fi SSID -> vpnlan (through awg0 only)
# - existing LAN/Wi-Fi -> WAN
# - pbr + firewall kill switch for vpnlan

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || {
        echo "ERROR: required command not found: $1" >&2
        exit 1
    }
}

trim() {
    echo "$1" | sed "s/^[[:space:]]*//;s/[[:space:]]*$//"
}

cfg_set_if_nonempty() {
    section="$1"
    key="$2"
    value="$3"
    if [ -n "$value" ]; then
        uci set "network.${section}.${key}=$value"
    else
        uci -q delete "network.${section}.${key}" || true
    fi
}

require_cmd uci
require_cmd sed
require_cmd grep
require_cmd cut

if [ "$(id -u)" != "0" ]; then
    echo "ERROR: run as root on OpenWrt router." >&2
    exit 1
fi

CFG_PATH="${1:-}"
if [ -z "$CFG_PATH" ]; then
    printf "Path to Amnezia config file: "
    read -r CFG_PATH
fi

if [ ! -f "$CFG_PATH" ]; then
    echo "ERROR: config file not found: $CFG_PATH" >&2
    exit 1
fi

# Parsed values
ADDRESS=""
DNS_RAW=""
PRIVATE_KEY=""
JC=""
JMIN=""
JMAX=""
S1=""
S2=""
S3=""
S4=""
H1=""
H2=""
H3=""
H4=""
I1=""
I2=""
I3=""
I4=""
I5=""
PUBLIC_KEY=""
PRESHARED_KEY=""
ALLOWED_IPS_RAW=""
ENDPOINT=""
PERSISTENT_KEEPALIVE=""

SECTION=""
while IFS= read -r raw_line || [ -n "$raw_line" ]; do
    line="$(trim "$raw_line")"
    [ -z "$line" ] && continue

    case "$line" in
        \#*|\;*)
            continue
            ;;
        "[Interface]")
            SECTION="Interface"
            continue
            ;;
        "[Peer]")
            SECTION="Peer"
            continue
            ;;
    esac

    key="$(trim "$(echo "$line" | cut -d'=' -f1)")"
    val="$(trim "$(echo "$line" | cut -d'=' -f2-)")"

    case "$SECTION:$key" in
        Interface:Address) ADDRESS="$val" ;;
        Interface:DNS) DNS_RAW="$val" ;;
        Interface:PrivateKey) PRIVATE_KEY="$val" ;;
        Interface:Jc) JC="$val" ;;
        Interface:Jmin) JMIN="$val" ;;
        Interface:Jmax) JMAX="$val" ;;
        Interface:S1) S1="$val" ;;
        Interface:S2) S2="$val" ;;
        Interface:S3) S3="$val" ;;
        Interface:S4) S4="$val" ;;
        Interface:H1) H1="$val" ;;
        Interface:H2) H2="$val" ;;
        Interface:H3) H3="$val" ;;
        Interface:H4) H4="$val" ;;
        Interface:I1) I1="$val" ;;
        Interface:I2) I2="$val" ;;
        Interface:I3) I3="$val" ;;
        Interface:I4) I4="$val" ;;
        Interface:I5) I5="$val" ;;
        Peer:PublicKey) PUBLIC_KEY="$val" ;;
        Peer:PresharedKey) PRESHARED_KEY="$val" ;;
        Peer:AllowedIPs) ALLOWED_IPS_RAW="$val" ;;
        Peer:Endpoint) ENDPOINT="$val" ;;
        Peer:PersistentKeepalive) PERSISTENT_KEEPALIVE="$val" ;;
    esac
done < "$CFG_PATH"

if [ -z "$ADDRESS" ] || [ -z "$PRIVATE_KEY" ] || [ -z "$PUBLIC_KEY" ] || [ -z "$ENDPOINT" ]; then
    echo "ERROR: config parse failed. Required: Address, PrivateKey, PublicKey, Endpoint." >&2
    exit 1
fi

printf "VPN SSID name [WiFiVPN]: "
read -r SSID
SSID="${SSID:-WiFiVPN}"

printf "VPN SSID password (min 8 chars): "
read -r WIFI_KEY
if [ "${#WIFI_KEY}" -lt 8 ]; then
    echo "ERROR: Wi-Fi password must be at least 8 characters." >&2
    exit 1
fi

printf "Wi-Fi radio device [radio1]: "
read -r WIFI_RADIO
WIFI_RADIO="${WIFI_RADIO:-radio1}"

printf "VPN Wi-Fi subnet CIDR [192.168.50.1/24]: "
read -r VPNLAN_CIDR
VPNLAN_CIDR="${VPNLAN_CIDR:-192.168.50.1/24}"
VPNLAN_IP="$(echo "$VPNLAN_CIDR" | cut -d'/' -f1)"
VPNLAN_MASK_BITS="$(echo "$VPNLAN_CIDR" | cut -d'/' -f2)"
if [ "$VPNLAN_MASK_BITS" != "24" ]; then
    echo "WARN: script currently uses netmask 255.255.255.0 for DHCP assumptions."
fi

printf "Main LAN subnet for direct WAN routing [192.168.1.0/24]: "
read -r LAN_CIDR
LAN_CIDR="${LAN_CIDR:-192.168.1.0/24}"

ENDPOINT_HOST="$(echo "$ENDPOINT" | cut -d':' -f1)"
ENDPOINT_PORT="$(echo "$ENDPOINT" | cut -d':' -f2)"
if [ -z "$ENDPOINT_HOST" ] || [ -z "$ENDPOINT_PORT" ]; then
    echo "ERROR: Endpoint must be host:port, got '$ENDPOINT'" >&2
    exit 1
fi

echo "Applying UCI configuration..."

# network: awg interface
uci -q delete network.awg0
uci set network.awg0='interface'
uci set network.awg0.proto='amneziawg'
uci set network.awg0.private_key="$PRIVATE_KEY"
uci add_list network.awg0.addresses="$ADDRESS"
uci set network.awg0.auto='1'

# DNS
uci -q delete network.awg0.dns || true
if [ -n "$DNS_RAW" ]; then
    echo "$DNS_RAW" | tr ',' '\n' | while IFS= read -r dns; do
        dns_trimmed="$(trim "$dns")"
        [ -n "$dns_trimmed" ] && uci add_list network.awg0.dns="$dns_trimmed"
    done
fi

# Amnezia params (required awg_ prefix on OpenWrt)
cfg_set_if_nonempty "awg0" "awg_jc" "$JC"
cfg_set_if_nonempty "awg0" "awg_jmin" "$JMIN"
cfg_set_if_nonempty "awg0" "awg_jmax" "$JMAX"
cfg_set_if_nonempty "awg0" "awg_s1" "$S1"
cfg_set_if_nonempty "awg0" "awg_s2" "$S2"
cfg_set_if_nonempty "awg0" "awg_s3" "$S3"
cfg_set_if_nonempty "awg0" "awg_s4" "$S4"
cfg_set_if_nonempty "awg0" "awg_h1" "$H1"
cfg_set_if_nonempty "awg0" "awg_h2" "$H2"
cfg_set_if_nonempty "awg0" "awg_h3" "$H3"
cfg_set_if_nonempty "awg0" "awg_h4" "$H4"
cfg_set_if_nonempty "awg0" "awg_i1" "$I1"
cfg_set_if_nonempty "awg0" "awg_i2" "$I2"
cfg_set_if_nonempty "awg0" "awg_i3" "$I3"
cfg_set_if_nonempty "awg0" "awg_i4" "$I4"
cfg_set_if_nonempty "awg0" "awg_i5" "$I5"

# cleanup legacy key names if present
for key in jc jmin jmax s1 s2 s3 s4 h1 h2 h3 h4 i1 i2 i3 i4 i5; do
    uci -q delete "network.awg0.${key}" || true
done

# network: peer section
uci -q delete network.awg0_peer
for sec in $(uci show network | sed -n "s/^network\.\([^=]*\)=amneziawg_awg0$/\1/p"); do
    uci -q delete "network.$sec" || true
done
PEER_SEC="$(uci add network amneziawg_awg0)"
uci set "network.${PEER_SEC}.public_key=$PUBLIC_KEY"
if [ -n "$PRESHARED_KEY" ]; then
    uci set "network.${PEER_SEC}.preshared_key=$PRESHARED_KEY"
fi
uci set "network.${PEER_SEC}.endpoint_host=$ENDPOINT_HOST"
uci set "network.${PEER_SEC}.endpoint_port=$ENDPOINT_PORT"
uci -q delete "network.${PEER_SEC}.allowed_ips" || true
if [ -n "$ALLOWED_IPS_RAW" ]; then
    echo "$ALLOWED_IPS_RAW" | tr ',' '\n' | while IFS= read -r cidr; do
        cidr_trimmed="$(trim "$cidr")"
        [ -n "$cidr_trimmed" ] && uci add_list "network.${PEER_SEC}.allowed_ips=$cidr_trimmed"
    done
else
    uci add_list "network.${PEER_SEC}.allowed_ips=0.0.0.0/0"
    uci add_list "network.${PEER_SEC}.allowed_ips=::/0"
fi
if [ -n "$PERSISTENT_KEEPALIVE" ]; then
    uci set "network.${PEER_SEC}.persistent_keepalive=$PERSISTENT_KEEPALIVE"
fi
uci set "network.${PEER_SEC}.route_allowed_ips=0"

# vpnlan interface
uci -q delete network.vpnlan
uci -q delete network.br_vpnlan
uci set network.br_vpnlan='device'
uci set network.br_vpnlan.type='bridge'
uci set network.br_vpnlan.name='br-vpnlan'
uci set network.vpnlan='interface'
uci set network.vpnlan.proto='static'
uci set network.vpnlan.device='br-vpnlan'
uci set network.vpnlan.ipaddr="$VPNLAN_IP"
uci set network.vpnlan.netmask='255.255.255.0'
uci set network.vpnlan.ip6assign='0'

# dhcp: vpnlan
uci -q delete dhcp.vpnlan
uci set dhcp.vpnlan='dhcp'
uci set dhcp.vpnlan.interface='vpnlan'
uci set dhcp.vpnlan.start='100'
uci set dhcp.vpnlan.limit='150'
uci set dhcp.vpnlan.leasetime='12h'
uci set dhcp.vpnlan.ignore='0'
uci set dhcp.vpnlan.ra='disabled'
uci set dhcp.vpnlan.dhcpv6='disabled'
uci set dhcp.vpnlan.ndp='disabled'

# Separate DNS by network (optional but stable in split-tunnel)
uci -q delete dhcp.lan.dhcp_option || true
uci add_list dhcp.lan.dhcp_option='6,1.1.1.1,8.8.8.8'
uci -q delete dhcp.vpnlan.dhcp_option || true
if [ -n "$DNS_RAW" ]; then
    dns_csv="$(echo "$DNS_RAW" | sed 's/[[:space:]]//g')"
    uci add_list dhcp.vpnlan.dhcp_option="6,${dns_csv}"
else
    uci add_list dhcp.vpnlan.dhcp_option='6,1.1.1.1,1.0.0.1'
fi

# wireless: create dedicated VPN SSID
WIFI_SEC="$(uci add wireless wifi-iface)"
uci set "wireless.${WIFI_SEC}.device=$WIFI_RADIO"
uci set "wireless.${WIFI_SEC}.mode=ap"
uci set "wireless.${WIFI_SEC}.network=vpnlan"
uci set "wireless.${WIFI_SEC}.ssid=$SSID"
uci set "wireless.${WIFI_SEC}.encryption=psk2"
uci set "wireless.${WIFI_SEC}.key=$WIFI_KEY"
uci set "wireless.${WIFI_SEC}.disabled=0"

# firewall: zones + forwarding (kill switch behavior for vpnlan)
uci -q delete firewall.vpn
uci set firewall.vpn='zone'
uci set firewall.vpn.name='vpn'
uci add_list firewall.vpn.network='awg0'
uci set firewall.vpn.input='REJECT'
uci set firewall.vpn.output='ACCEPT'
uci set firewall.vpn.forward='REJECT'
uci set firewall.vpn.masq='1'
uci set firewall.vpn.mtu_fix='1'

uci -q delete firewall.vpnlan
uci set firewall.vpnlan='zone'
uci set firewall.vpnlan.name='vpnlan'
uci add_list firewall.vpnlan.network='vpnlan'
uci set firewall.vpnlan.input='ACCEPT'
uci set firewall.vpnlan.output='ACCEPT'
uci set firewall.vpnlan.forward='REJECT'

uci -q delete firewall.vpnlan_to_vpn
uci set firewall.vpnlan_to_vpn='forwarding'
uci set firewall.vpnlan_to_vpn.src='vpnlan'
uci set firewall.vpnlan_to_vpn.dest='vpn'

uci -q delete firewall.lan_to_vpn || true

# ensure lan -> wan exists
HAS_LAN_WAN="0"
for sec in $(uci show firewall | sed -n "s/^firewall\.\([^=]*\)=forwarding$/\1/p"); do
    src="$(uci -q get "firewall.${sec}.src" || true)"
    dst="$(uci -q get "firewall.${sec}.dest" || true)"
    if [ "$src" = "lan" ] && [ "$dst" = "wan" ]; then
        HAS_LAN_WAN="1"
    fi
    if [ "$src" = "vpnlan" ] && [ "$dst" = "wan" ]; then
        uci -q delete "firewall.${sec}" || true
    fi
done
if [ "$HAS_LAN_WAN" = "0" ]; then
    uci set firewall.lan_to_wan='forwarding'
    uci set firewall.lan_to_wan.src='lan'
    uci set firewall.lan_to_wan.dest='wan'
fi

uci commit network
uci commit wireless
uci commit dhcp
uci commit firewall

echo "Installing/enabling PBR..."
opkg update
opkg install pbr luci-app-pbr
uci set pbr.config.enabled='1'
uci set pbr.config.strict_enforcement='1'
uci -q del_list pbr.config.supported_interface='awg0' || true
uci -q del_list pbr.config.supported_interface='wan' || true
uci add_list pbr.config.supported_interface='awg0'
uci add_list pbr.config.supported_interface='wan'

uci -q delete pbr.vpnwifi
uci set pbr.vpnwifi='policy'
uci set pbr.vpnwifi.name='WiFiVPN via AWG'
uci set pbr.vpnwifi.src_addr="$(echo "$VPNLAN_IP" | cut -d. -f1-3).0/24"
uci set pbr.vpnwifi.interface='awg0'

uci -q delete pbr.lan_wan
uci set pbr.lan_wan='policy'
uci set pbr.lan_wan.name='LAN via WAN'
uci set pbr.lan_wan.src_addr="$LAN_CIDR"
uci set pbr.lan_wan.interface='wan'

uci commit pbr

echo "Restarting services..."
/etc/init.d/network restart
/etc/init.d/dnsmasq restart
/etc/init.d/firewall restart
wifi reload
/etc/init.d/pbr enable
/etc/init.d/pbr restart

echo
echo "Done."
echo "Verify:"
echo "  awg show"
echo "  /etc/init.d/pbr status"
echo "  ifconfig.io from normal Wi-Fi (should be WAN IP)"
echo "  ifconfig.io from $SSID (should be VPN IP)"
echo "Kill switch test:"
echo "  ifdown awg0  # internet on $SSID should drop completely"
