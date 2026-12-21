#!/usr/bin/env bash
# Jan Darpan — self-hosted backend on an Oracle Cloud Always Free Ampere VM (Ubuntu 24.04, arm64).
# Runs the open-source Supabase stack (Postgres + PostgREST + Auth + Storage + Realtime) so the
# app code keeps working unchanged, with no egress or row quotas. Caddy terminates TLS.
#
# Usage (on the VM):  sudo DOMAIN=db.jandarpan.news EMAIL=you@example.com bash bootstrap.sh
set -euo pipefail
: "${DOMAIN:?set DOMAIN, e.g. db.jandarpan.news}"
: "${EMAIL:?set EMAIL for Lets Encrypt TLS}"
SITE_URL="${SITE_URL:-https://www.jandarpan.news}"
STACK_DIR=/opt/jandarpan-db

apt-get update -y
apt-get install -y ca-certificates curl git jq openssl iptables-persistent caddy postgresql-client-16 || \
  apt-get install -y ca-certificates curl git jq openssl iptables-persistent postgresql-client
if ! command -v docker >/dev/null; then curl -fsSL https://get.docker.com | sh; fi
if ! command -v caddy >/dev/null; then
  apt-get install -y debian-keyring debian-archive-keyring apt-transport-https
  curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt > /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -y && apt-get install -y caddy
fi

# Oracle images ship with an iptables REJECT rule; open 80/443 only (Postgres stays private).
iptables -I INPUT 6 -m state --state NEW -p tcp --dport 80 -j ACCEPT
iptables -I INPUT 6 -m state --state NEW -p tcp --dport 443 -j ACCEPT
netfilter-persistent save

# Supabase self-hosting bundle (pinned to the official docker/ folder).
if [ ! -d "$STACK_DIR" ]; then
  git clone --depth 1 https://github.com/supabase/supabase /tmp/supabase-src
  cp -r /tmp/supabase-src/docker "$STACK_DIR"
  rm -rf /tmp/supabase-src
fi
cd "$STACK_DIR"

if [ ! -f .env ]; then
  cp .env.example .env
  b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
  sign() { # $1 role
    local header payload sig now exp
    now=$(date +%s); exp=$((now + 10*365*24*3600))
    header=$(printf '{"alg":"HS256","typ":"JWT"}' | b64url)
    payload=$(printf '{"role":"%s","iss":"supabase","iat":%s,"exp":%s}' "$1" "$now" "$exp" | b64url)
    sig=$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -hmac "$JWT_SECRET" -binary | b64url)
    printf '%s.%s.%s' "$header" "$payload" "$sig"
  }
  JWT_SECRET=$(openssl rand -hex 32)
  POSTGRES_PASSWORD=$(openssl rand -hex 24)
  DASHBOARD_PASSWORD=$(openssl rand -hex 16)
  ANON_KEY=$(sign anon)
  SERVICE_ROLE_KEY=$(sign service_role)
  setv() { sed -i "s|^$1=.*|$1=$2|" .env; }
  setv POSTGRES_PASSWORD "$POSTGRES_PASSWORD"
  setv JWT_SECRET "$JWT_SECRET"
  setv ANON_KEY "$ANON_KEY"
  setv SERVICE_ROLE_KEY "$SERVICE_ROLE_KEY"
  setv DASHBOARD_USERNAME jandarpan
  setv DASHBOARD_PASSWORD "$DASHBOARD_PASSWORD"
  setv SITE_URL "$SITE_URL"
  setv API_EXTERNAL_URL "https://$DOMAIN"
  setv SUPABASE_PUBLIC_URL "https://$DOMAIN"
  chmod 600 .env
fi

docker compose pull
docker compose up -d

cat > /etc/caddy/Caddyfile <<CADDY
{
  email $EMAIL
}
$DOMAIN {
  encode zstd gzip
  reverse_proxy localhost:8000
}
CADDY
systemctl reload caddy || systemctl restart caddy

echo
echo "Backend is up at https://$DOMAIN"
echo "Secrets are in $STACK_DIR/.env (root-only). Put these into Vercel:"
echo "  NEXT_PUBLIC_SUPABASE_URL=https://$DOMAIN"
echo "  NEXT_PUBLIC_SUPABASE_ANON_KEY=<ANON_KEY from .env>"
echo "  SUPABASE_SERVICE_ROLE_KEY=<SERVICE_ROLE_KEY from .env>"
