#!/usr/bin/env bash
# Haelt die UFW-Regeln mit den veroeffentlichten Cloudflare-Edge-Bereichen
# synchron: Port 80/443 nur noch von Cloudflare aus erreichbar.
#
# Hintergrund: Cloudflare Access schuetzt nur Traffic, der durch Cloudflare
# kommt. Ohne diese Regel ist jeder Dienst ueber die Server-IP direkt
# erreichbar und die Access-Policy damit wirkungslos.
#
#   cloudflare-ufw.sh --dry-run   nur zeigen, nichts aendern
#
# Zertifikate werden per DNS-01 erneuert, Port 80 wird dafuer nicht gebraucht.

set -euo pipefail

PORTS=(80 443)
COMMENT="cf-edge"
MARKER="cloudflare-ufw"

DRY=0
[[ "${1:-}" == "--dry-run" ]] && DRY=1

log() { echo "[$MARKER] $*"; }
run() {
    if (( DRY )); then
        echo "  + $*"
    else
        "$@"
    fi
}

TMP="$(mktemp -t cf-ranges.XXXXXX)"
trap 'rm -f "$TMP"' EXIT

for url in https://www.cloudflare.com/ips-v4 https://www.cloudflare.com/ips-v6; do
    if ! curl -fsS --max-time 25 "$url" >> "$TMP"; then
        log "FEHLER: $url nicht abrufbar, abbrechen (Regeln bleiben unveraendert)"
        exit 1
    fi
    echo >> "$TMP"
done

mapfile -t RANGES < <(grep -E '^[0-9a-fA-F:.]+/[0-9]+$' "$TMP")
COUNT=${#RANGES[@]}

# Schutz gegen kaputte Antworten: Cloudflare publiziert derzeit ~22 Netze.
if (( COUNT < 10 )); then
    log "FEHLER: nur $COUNT Netze erhalten, das ist zu wenig. Abbruch."
    exit 1
fi
log "$COUNT Cloudflare-Netze geladen"

# 1. Erst die neuen Regeln anlegen (Reihenfolge zaehlt: nie erst loeschen).
for net in "${RANGES[@]}"; do
    for port in "${PORTS[@]}"; do
        run ufw allow from "$net" to any port "$port" proto tcp comment "$COMMENT" >/dev/null
    done
done
log "Regeln fuer Port ${PORTS[*]} gesetzt"

# 2. Danach die alten cf-edge-Regeln entfernen (absteigende Nummern).
mapfile -t OLD < <(
    ufw status numbered \
        | awk -v c="# $COMMENT" 'index($0, c) { gsub(/[\[\]]/, "", $1); print $1 }' \
        | sort -rn
)
# Die eben angelegten Regeln stehen am Ende; nur die davor liegenden loeschen.
NEW_PER_NET=$(( ${#PORTS[@]} ))
KEEP=$(( COUNT * NEW_PER_NET ))
if (( ${#OLD[@]} > KEEP )); then
    for n in "${OLD[@]:KEEP}"; do
        run ufw --force delete "$n" >/dev/null
    done
    log "alte Regeln entfernt"
fi

# 3. Die pauschalen Freigaben fuer 80/443 entfernen.
if (( DRY )); then
    echo "  + ufw delete allow 80/tcp"
    echo "  + ufw delete allow 443/tcp"
else
    ufw --force delete allow 80/tcp  >/dev/null 2>&1 || true
    ufw --force delete allow 443/tcp >/dev/null 2>&1 || true
fi
log "pauschale 80/443-Freigaben entfernt"

# 4. Verifikation: es muss mindestens ein Treffer pro Port bleiben.
if (( ! DRY )); then
    left=$(ufw status | grep -c "# $COMMENT" || true)
    if (( left < COUNT )); then
        log "WARNUNG: nur $left cf-edge-Regeln aktiv, erwartet >= $COUNT"
        exit 1
    fi
    log "OK: $left cf-edge-Regeln aktiv, 80/443 nur aus Cloudflare erreichbar"
fi
