#!/bin/bash
# 巴西节点一键安装：VLESS+Reality(443/TCP) + Hysteria2(8443/UDP)
# 适用：Debian 12 / root。重跑会生成新密钥，旧链接失效。
set -e

echo "[1/6] 更新系统并装基础工具..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y curl openssl ca-certificates iproute2

echo "[2/6] 安装 sing-box（官方脚本）..."
curl -fsSL https://sing-box.app/install.sh | sh
sing-box version

echo "[3/6] 开启 BBR..."
cat > /etc/sysctl.d/99-bbr.conf <<'EOF'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
EOF
sysctl --system >/dev/null 2>&1 || true
sysctl net.ipv4.tcp_congestion_control || true

echo "[4/6] 生成密钥和配置..."
UUID=$(sing-box generate uuid)
KEYPAIR=$(sing-box generate reality-keypair)
PRIVATE_KEY=$(echo "$KEYPAIR" | awk '/PrivateKey/{print $NF}')
PUBLIC_KEY=$(echo "$KEYPAIR" | awk '/PublicKey/{print $NF}')
SHORT_ID=$(openssl rand -hex 4)
HY2_PASS=$(openssl rand -hex 16)
SERVER_IP=$(curl -fsS4 https://api.ipify.org || curl -fsS4 https://icanhazip.com || hostname -I | awk '{print $1}')

mkdir -p /etc/sing-box
[ -f /etc/sing-box/config.json ] && cp /etc/sing-box/config.json "/etc/sing-box/config.json.bak.$(date +%Y%m%d%H%M%S)"

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
  -keyout /etc/sing-box/key.pem -out /etc/sing-box/cert.pem \
  -subj "/CN=www.bing.com" -addext "subjectAltName=DNS:www.bing.com" >/dev/null 2>&1

cat > /etc/sing-box/config.json <<EOF
{
  "log": { "level": "warn", "timestamp": true },
  "inbounds": [
    {
      "type": "vless",
      "tag": "vless-in",
      "listen": "::",
      "listen_port": 443,
      "users": [
        { "name": "brx16", "uuid": "$UUID", "flow": "xtls-rprx-vision" }
      ],
      "tls": {
        "enabled": true,
        "server_name": "www.microsoft.com",
        "reality": {
          "enabled": true,
          "handshake": { "server": "www.microsoft.com", "server_port": 443 },
          "private_key": "$PRIVATE_KEY",
          "short_id": ["$SHORT_ID"]
        }
      }
    },
    {
      "type": "hysteria2",
      "tag": "hy2-in",
      "listen": "::",
      "listen_port": 8443,
      "users": [
        { "name": "brx16", "password": "$HY2_PASS" }
      ],
      "tls": {
        "enabled": true,
        "server_name": "www.bing.com",
        "certificate_path": "/etc/sing-box/cert.pem",
        "key_path": "/etc/sing-box/key.pem"
      }
    }
  ],
  "outbounds": [
    { "type": "direct", "tag": "direct" }
  ]
}
EOF

chmod 600 /etc/sing-box/key.pem /etc/sing-box/config.json
if id sing-box >/dev/null 2>&1; then
  chown -R sing-box:sing-box /etc/sing-box
fi

# 本机 ufw 若在运行就放行端口（没装/没开就跳过，不会锁 SSH）
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
  ufw allow 443/tcp
  ufw allow 8443/udp
fi

echo "[5/6] 检查配置并启动..."
sing-box check -c /etc/sing-box/config.json
systemctl enable sing-box >/dev/null 2>&1 || true
systemctl restart sing-box
sleep 1
systemctl is-active sing-box

echo "[6/6] 设置防掉线：崩溃自动重启 + 开机自启..."
mkdir -p /etc/systemd/system/sing-box.service.d
printf '[Service]\nRestart=on-failure\nRestartSec=5\n' > /etc/systemd/system/sing-box.service.d/restart.conf
systemctl daemon-reload
systemctl enable sing-box >/dev/null 2>&1 || true
systemctl is-enabled sing-box
systemctl is-active sing-box
ss -tulnp | grep -E ':443 |:8443 ' || true

VLESS_LINK="vless://${UUID}@${SERVER_IP}:443?encryption=none&flow=xtls-rprx-vision&security=reality&type=tcp&sni=www.microsoft.com&fp=chrome&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}#BR-Reality"
HY2_LINK="hysteria2://${HY2_PASS}@${SERVER_IP}:8443/?sni=www.bing.com&insecure=1#BR-Hysteria2"

printf '%s\n%s\n' "$VLESS_LINK" "$HY2_LINK" > /root/node-links.txt
chmod 600 /root/node-links.txt

echo ""
echo "================ 安装完成，复制下面两条链接保存好（别外发）================"
echo "$VLESS_LINK"
echo "$HY2_LINK"
echo "=========================================================================="
echo "链接也存到了服务器 /root/node-links.txt，以后查看：cat /root/node-links.txt"
