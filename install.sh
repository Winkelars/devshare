#!/usr/bin/env bash
# Installation von devshare. Muss im geklonten Repo laufen, als root.
#
#   sudo ./install.sh --domain example.com --github-user deinname
#
# Idempotent: mehrfaches Ausfuehren aktualisiert die Dateien, ohne bestehende
# Freigaben oder Zertifikate zu verlieren.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFIX="/opt/devshare"
DOMAIN=""
GITHUB_USER=""
GITHUB_ORG=""
EMAIL=""
SKIP_CERT=0
SKIP_PROXY=0

RED=$'\033[31m'; YEL=$'\033[33m'; DIM=$'\033[2m'; OFF=$'\033[0m'
die()  { echo "${RED}Fehler:${OFF} $*" >&2; exit 1; }
warn() { echo "${YEL}Hinweis:${OFF} $*"; }
step() { echo; echo "==> $*"; }

usage() {
    sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'
    cat <<'EOF'

Optionen:
  --prefix <dir>         Installationsverzeichnis (Standard /opt/devshare)
  --domain <name>        oeffentliche Domain (Pflicht), z. B. example.com
  --github-user <login>  genau ein GitHub-Konto zulassen
  --github-org <org>     stattdessen eine ganze Organisation zulassen
  --email <adresse>      Kontakt fuer Let's Encrypt
  --skip-cert            kein Zertifikat anfordern (existiert bereits)
  --skip-proxy           oauth2-proxy nicht starten (nur Dateien anlegen)
EOF
    exit "${1:-1}"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --prefix)      PREFIX="$2"; shift 2 ;;
        --domain)      DOMAIN="$2"; shift 2 ;;
        --github-user) GITHUB_USER="$2"; shift 2 ;;
        --github-org)  GITHUB_ORG="$2"; shift 2 ;;
        --email)       EMAIL="$2"; shift 2 ;;
        --skip-cert)   SKIP_CERT=1; shift ;;
        --skip-proxy)  SKIP_PROXY=1; shift ;;
        -h|--help)     usage 0 ;;
        *) die "Unbekannte Option: $1" ;;
    esac
done

[[ $EUID -eq 0 ]] || die "Bitte als root ausfuehren: sudo $0 --domain …"
[[ -n "$DOMAIN" ]] || die "--domain fehlt (siehe --help)"
[[ -n "$GITHUB_USER" || -n "$GITHUB_ORG" ]] \
    || die "--github-user oder --github-org angeben"
[[ -z "$GITHUB_USER" || -z "$GITHUB_ORG" ]] \
    || die "--github-user und --github-org schliessen sich aus"

command -v nginx >/dev/null || die "nginx ist nicht installiert"
command -v docker >/dev/null || die "docker ist nicht installiert"
command -v certbot >/dev/null || warn "certbot fehlt – Zertifikat muss anders kommen"

# Fuer nginx-Regex: Punkte muessen escaped sein. sed braucht im Ersatztext
# einen doppelten Backslash, damit am Ende "\.@DOMAIN_RE@" -> "\.example\.com"
# wird und nicht "\.example.com".
DOMAIN_RE="${DOMAIN//./\\\\.}"

render() {  # $1 = quelldatei, $2 = ziel
    sed -e "s|@DOMAIN_RE@|$DOMAIN_RE|g" \
        -e "s|@DOMAIN@|$DOMAIN|g" \
        -e "s|@GITHUB_USER@|$GITHUB_USER|g" \
        -e "s|@GITHUB_ORG@|$GITHUB_ORG|g" \
        "$1" > "$2"
}

# ---------------------------------------------------------------- Router

step "Interner Router (/etc/nginx-dev)"
install -d -m 755 /etc/nginx-dev
render "$REPO_DIR/nginx/router.conf" /etc/nginx-dev/nginx.conf

if [[ ! -f /etc/nginx-dev/routes.map ]]; then
    cat > /etc/nginx-dev/routes.map <<'EOF'
# Host                          Backend
# ---------------------------------------------------------------------------
# Wird von devshare gepflegt. Von Hand editieren ist moeglich, danach:
#   nginx -t -c /etc/nginx-dev/nginx.conf && systemctl reload nginx-dev
EOF
    echo "  routes.map angelegt"
else
    echo "  routes.map existiert, unveraendert gelassen"
fi

render "$REPO_DIR/systemd/nginx-dev.service" /etc/systemd/system/nginx-dev.service
systemctl daemon-reload
systemctl enable nginx-dev >/dev/null 2>&1 || true
systemctl restart nginx-dev
nginx -t -q -c /etc/nginx-dev/nginx.conf || die "Router-Konfiguration ungueltig"
echo "  nginx-dev laeuft auf 127.0.0.1:8090"

# ---------------------------------------------------------------- CLI

step "CLI (/usr/local/bin/devshare)"
render "$REPO_DIR/bin/devshare" /usr/local/bin/devshare
chmod 755 /usr/local/bin/devshare
install -d -m 755 /var/lib/devshare
echo "  installiert"

# ---------------------------------------------------------------- oauth2-proxy

step "oauth2-proxy"
if docker ps --format '{{.Names}}' | grep -qx dev-oauth2-proxy; then
    running=$(docker inspect dev-oauth2-proxy --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' 2>/dev/null || true)
    if [[ -n "$running" && "$running" != "$PREFIX" ]]; then
        die "dev-oauth2-proxy laeuft bereits aus $running.
Bitte dort 'docker compose down' ausfuehren, oder --prefix $running verwenden."
    fi
fi
install -d -m 755 "$PREFIX"
install -m 644 "$REPO_DIR/oauth2-proxy/request.py" "$PREFIX/request.py"
render "$REPO_DIR/oauth2-proxy/docker-compose.yml" "$PREFIX/docker-compose.yml"

# Freigabeliste und Anfrage-Ordner
if [[ ! -f "$PREFIX/allowed-users" ]]; then
    render "$REPO_DIR/oauth2-proxy/allowed-users.example" "$PREFIX/allowed-users"
    # Erstnutzer eintragen, sonst kommt niemand durch
    echo "$GITHUB_USER" >> "$PREFIX/allowed-users"
    echo "  allowed-users angelegt ($GITHUB_USER)"
fi
install -d -m 777 "$PREFIX/requests"

if [[ ! -f "$PREFIX/.env" ]]; then
    COOKIE="$(openssl rand -hex 16)"
    cat > "$PREFIX/.env" <<EOF
# GitHub-OAuth-App: https://github.com/settings/developers -> OAuth Apps -> New
# Callback-URL: https://auth.$DOMAIN/oauth2/callback
OAUTH2_PROXY_CLIENT_ID=CHANGEME
OAUTH2_PROXY_CLIENT_SECRET=CHANGEME

# Signiert die Session-Cookies. Aendern = alle Logins ungueltig.
OAUTH2_PROXY_COOKIE_SECRET=$COOKIE

# Allowlist (kommagetrennt). Gepflegt mit: devshare allow add|remove|list
OAUTH2_PROXY_GITHUB_USER=$GITHUB_USER

# Push bei neuen Zugriffsanfragen (optional)
# DEVSHARE_NTFY_URL=https://ntfy.example.com
# DEVSHARE_NTFY_TOPIC=devshare-access
EOF
    chmod 600 "$PREFIX/.env"
    warn "Client-ID und Secret in $PREFIX/.env eintragen."
    warn "Callback-URL fuer die GitHub-App: https://auth.$DOMAIN/oauth2/callback"
else
    echo "  .env existiert, unveraendert gelassen"
fi

if [[ $SKIP_PROXY -eq 0 ]]; then
    ( cd "$PREFIX" && docker compose up -d ) || warn "oauth2-proxy konnte nicht starten"
else
    echo "  uebersprungen (--skip-proxy)"
fi

# ---------------------------------------------------------------- Zertifikat

if [[ $SKIP_CERT -eq 0 ]]; then
    step "TLS-Zertifikat"
    if [[ -d "/etc/letsencrypt/live/$DOMAIN" ]]; then
        echo "  Zertifikat fuer $DOMAIN existiert bereits"
    else
        warn "Kein Zertifikat unter /etc/letsencrypt/live/$DOMAIN gefunden."
        warn "devshare braucht ein Wildcard-Zertifikat fuer *.$DOMAIN."
        warn "Beispiel mit Cloudflare-DNS (Plugin certbot-dns-cloudflare):"
        echo
        echo "    certbot certonly --dns-cloudflare \\"
        echo "        --dns-cloudflare-credentials /etc/letsencrypt/cloudflare.ini \\"
        echo "        -d '*.$DOMAIN' -d '$DOMAIN' --cert-name '$DOMAIN'"
        echo
        warn "Ohne Zertifikat laesst sich nginx nicht laden."
    fi
fi

# ---------------------------------------------------------------- nginx-Sites

step "Externer Einstieg (dev-*.$DOMAIN)"
render "$REPO_DIR/nginx/devshare.conf" /etc/nginx/sites-available/devshare
ln -sfn /etc/nginx/sites-available/devshare /etc/nginx/sites-enabled/devshare

step "Login-Endpunkt (auth.$DOMAIN)"
render "$REPO_DIR/nginx/auth.conf" /etc/nginx/sites-available/devshare-auth
ln -sfn /etc/nginx/sites-available/devshare-auth /etc/nginx/sites-enabled/devshare-auth

# WebSocket-Map nur einmal anlegen
if ! grep -rqs "connection_upgrade" /etc/nginx/conf.d/ /etc/nginx/nginx.conf; then
    cat > /etc/nginx/conf.d/websocket-upgrade.conf <<'EOF'
# Wird von devshare.conf genutzt (WebSocket-Weiterleitung).
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}
EOF
    echo "  websocket-upgrade.conf angelegt"
fi

if nginx -t 2>/dev/null; then
    systemctl reload nginx
    echo "  nginx neu geladen"
else
    warn "nginx -t schlaegt fehl – Site ist verlinkt, aber nicht aktiv."
    warn "Haeufigste Ursache: Zertifikat fuer $DOMAIN fehlt noch."
    nginx -t || true
fi

# ---------------------------------------------------------------- Abschluss

cat <<EOF

Fertig.

  Naechste Schritte
  1. GitHub-OAuth-App anlegen:
       https://github.com/settings/developers -> OAuth Apps -> New
       Homepage:      https://auth.$DOMAIN
       Callback-URL:  https://auth.$DOMAIN/oauth2/callback
  2. Client-ID und Secret in $PREFIX/.env eintragen
  3. cd $PREFIX && docker compose up -d
  4. Test:  devshare 8000   (irgendein lokaler Port)

  DNS: *.$DOMAIN muss auf diesen Server zeigen.
  Firewall: 80/443 muessen erreichbar sein (ggf. nur fuer Cloudflare-Ranges).
EOF
