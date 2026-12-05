# devshare

Flüchtige HTTPS-Subdomains für lokal laufende Dienste — geschützt durch eine
Anmeldung mit GitHub.

```bash
$ devshare 3001
  https://dev-k3m7xq.example.com

  127.0.0.1:3001  |  Anmeldung: GitHub
  Läuft ab in 90m (05.12. 13:48).
```

Ein Befehl, eine URL, ein Login. Nach 90 Minuten ist der Eintrag wieder weg.

## Wofür

Man hat etwas lokal am Laufen — einen Dev-Server auf `127.0.0.1:3000`, eine
Vorschau, ein Dashboard — und will es kurz von unterwegs oder von einem anderen
Gerät ansehen. Es ist nicht für die Öffentlichkeit bestimmt, aber man möchte
auch nicht Ports in der Firewall aufreißen oder ein VPN aufbauen.

devshare macht daraus eine URL, die nur mit gültigem GitHub-Login etwas
ausliefert. Ohne Login gibt es keinen Inhalt, nur einen Redirect zu GitHub.

Das ist kein Ersatz für Cloudflare Access oder ein VPN, sondern der kleinste
gemeinsame Nenner: **ein offener Port (443), dein eigener nginx, dein Zertifikat,
deine Anmeldung.**

## Wie es funktioniert

```
Browser
  │  TLS (Wildcard *.<domain>, Let's Encrypt, DNS-01)
  ▼
nginx :443
  ├── dev-*.<domain>   (Site "devshare")
  │     ├── auth_request ──► oauth2-proxy ──► github.com
  │     └── 127.0.0.1:8090  (interner Router, nur Loopback)
  │            └── Backend laut /etc/nginx-dev/routes.map
  │
  └── auth.<domain>    (Site "devshare-auth")
        └── /oauth2/ ──► oauth2-proxy   (Login, Callback, Logout)
```

Der Login läuft über einen eigenen Hostnamen `auth.<domain>`. Das ist nötig,
weil GitHub eine feste Callback-URL verlangt — eine zufällige Freigabe wäre
nach dem ersten Ablauf ungültig.

Zwei nginx-Instanzen mit Absicht:

- **Der Haupt-nginx** (`:443`) macht TLS und die Anmeldung. Er ist der einzige
  Einstieg von außen.
- **Der Router** (`127.0.0.1:8090`) macht nur Host-Zuordnung. Er läuft in einer
  eigenen systemd-Unit mit eigener Konfiguration, damit ein Fehler dort nicht
  die produktiven Sites mitreißt.

Fällt oauth2-proxy aus, liefert `auth_request` einen Fehler und nginx gibt
nichts frei. Es gibt keinen Zustand, in dem ein Dienst ungeschützt erreichbar
ist.

## Voraussetzungen

| | |
|---|---|
| **Server** | Linux mit systemd, öffentlich erreichbar auf 443 |
| **nginx** | installiert, mit `sites-available`/`sites-enabled` |
| **Docker** | für oauth2-proxy (Compose v2) |
| **Zertifikat** | Wildcard `*.<domain>` unter `/etc/letsencrypt/live/<domain>/` |
| **DNS** | Wildcard `*.<domain>` zeigt auf den Server |
| **GitHub** | OAuth-App (kostenlos) |

Das Wildcard-Zertifikat ist der einzige nicht-triviale Teil. Es geht nicht über
HTTP-01, weil die Subdomains vorher nicht existieren — also DNS-01:

```bash
apt install certbot python3-certbot-dns-cloudflare

cat > /etc/letsencrypt/cloudflare.ini <<'EOF'
dns_cloudflare_api_token = <token mit Zone:DNS:Edit>
EOF
chmod 600 /etc/letsencrypt/cloudflare.ini

certbot certonly --dns-cloudflare \
    --dns-cloudflare-credentials /etc/letsencrypt/cloudflare.ini \
    -d '*.example.com' -d 'example.com' --cert-name 'example.com'
```

Jeder andere DNS-Provider mit certbot-Plugin funktioniert genauso.

## Installation

```bash
git clone https://github.com/Winkelars/devshare.git
cd devshare
sudo ./install.sh --domain example.com --github-user deinname
```

Das Installationsverzeichnis ist standardmäßig `/opt/devshare`. Mit
`--prefix /pfad/dazu` lässt es sich verlegen — sinnvoll, wenn deine übrigen
Container unter einem anderen Dach liegen:

```bash
sudo ./install.sh --prefix  /home/benutzer/Production/devshare \
                  --domain  example.com --github-user deinname
```

Alle Pfade in dieser Anleitung zeigen auf `/opt/devshare`; mit `--prefix`
entsprechend auf das gewählte Verzeichnis. Der Befehl `devshare` kennt den
Pfad, du musst ihn nirgends doppelt eintragen.

Das Skript legt an:

| Pfad | Inhalt |
|---|---|
| `/usr/local/bin/devshare` | CLI |
| `/etc/nginx-dev/nginx.conf` | interner Router |
| `/etc/nginx-dev/routes.map` | Host → Backend, von devshare gepflegt |
| `/etc/nginx/sites-available/devshare` | externer Einstieg (TLS + Login) |
| `/etc/nginx/sites-available/devshare-auth` | Login-Endpunkt `auth.<domain>` |
| `/etc/systemd/system/nginx-dev.service` | Router-Unit |
| `/opt/devshare/docker-compose.yml` | oauth2-proxy + Anfrage-Seite |
| `<prefix>/.env` | Client-ID, Secret, Cookie-Secret, Allowlist (0600) |
| `/opt/devshare/allowed-users` | wer sich anmelden darf |
| `/opt/devshare/requests/` | eingegangene Zugriffsanfragen |

Danach fehlt noch die GitHub-Anmeldung:

1. **https://github.com/settings/developers** → *OAuth Apps* → *New OAuth App*
   - Homepage: `https://auth.example.com`
   - Callback: `https://auth.example.com/oauth2/callback`
2. Client-ID und Secret in `<prefix>/.env` eintragen
3. `cd /opt/devshare && docker compose up -d`
4. Testen: `devshare 8000`

## Benutzung

```bash
devshare 3001                  # 90 Minuten
devshare                       # fragt nach dem Port
devshare 3001 --name wiki      # https://dev-wiki.example.com
devshare 3001 --ttl 2h         # andere Lebensdauer
devshare 3001 --permanent      # läuft nicht ab (Warnung + Rückfrage)
devshare list                  # aktive Freigaben mit Restzeit
devshare rm wiki               # sofort beenden
devshare allow list            # wer darf sich anmelden
devshare requests              # offene Zugriffsanfragen
```

### Lebensdauer

Standard sind **90 Minuten**. `--ttl` nimmt `30s`, `15m`, `2h` — alles ohne
Einheit wird als Sekunden gelesen.

`--permanent` hebt den Ablauf auf, verlangt aber eine Bestätigung:

```
  ACHTUNG: --permanent legt eine dauerhaft oeffentliche URL an.

    https://dev-tperm.example.com  ->  127.0.0.1:8088

  Sie laeuft nicht automatisch ab und muss mit
  "devshare rm tperm" von Hand entfernt werden.

  Dauerhaft anlegen? [j/N]
```

`--ttl` und `--permanent` schließen sich aus.

Der Ablauf läuft über einen transienten systemd-Timer
(`devshare-expire-<name>.timer`). Der überlebt Logout **und** Reboot — eine
Freigabe, die um 14:00 ablaufen soll, tut das auch, wenn der Server um 13:30
neu startet.

## Absicherung

- Der Router bindet **nur an Loopback**. Von außen ist 8090 nicht erreichbar.
- Jede Anfrage geht durch `auth_request`; ohne gültige Session kein Byte.
- Die Session gilt für alle Subdomains (Cookie-Domain `.<domain>`), 12 Stunden.
  Sie verlängert sich, solange sie benutzt wird: stündlich prüft oauth2-proxy
  den Zugang erneut gegen GitHub.
- Zugelassen wird genau ein GitHub-Konto (`--github-user`), oder eine
  Organisation (`--github-org`).

## Wer darf rein

Zwei Schichten, getrennt voneinander:

- **Authentifizierung** macht GitHub. Wer sich nicht als gültiges
  GitHub-Konto anmeldet, kommt an keiner Stelle weiter.
- **Autorisierung** macht eine Allowlist. Ein gültiges GitHub-Konto allein
  reicht nicht.

Die Liste liegt in `/opt/devshare/allowed-users` (ein Login pro Zeile) und wird
als `--github-user` an oauth2-proxy übergeben:

```bash
devshare allow list
sudo devshare allow add octocat
sudo devshare allow remove octocat
```

Der letzte Eintrag lässt sich nur mit `--force` entfernen — sonst sperrst du
dich selbst aus.

> **Wichtig:** Eine *leere* Liste bedeutet bei oauth2-proxy nicht „niemand",
> sondern „keine Einschränkung" — dann kommt **jeder** GitHub-Account durch.
> `devshare` schreibt deshalb einen Platzhalter, wenn die Liste leer wäre.

Alternativ zu einzelnen Konten lässt sich eine Organisation oder ein Team
zulassen (`OAUTH2_PROXY_GITHUB_ORG`, `OAUTH2_PROXY_GITHUB_TEAM` in `.env`).

### Zugriff anfragen

Unter `https://auth.<domain>/request` liegt eine öffentliche Seite ohne
Anmeldung (wer keinen Zugang hat, kann sich sonst nicht anmelden). Dort trägt
man den GitHub-Benutzernamen ein:

```bash
devshare requests              # offene Anfragen ansehen
sudo devshare allow add <login>
```

Mit gesetzter `DEVSHARE_NTFY_URL` kommt jede Anfrage zusätzlich als Push aufs
Handy. Freigegeben wird trotzdem von Hand — die Seite ist nur ein Postfach.

Der eingetragene Name ist dabei unverbindlich: freigegeben wird der *Name*,
hereinkommen kann nur, wer sich tatsächlich mit genau diesem Konto anmeldet.

### Wenn der Server auch Cloudflare nutzt

Wenn Port 443 offen ist, erreicht jeder mit der Server-IP **auch die anderen
Sites** auf diesem nginx — an welcher Cloudflare-Policy auch immer vorbei. Falls
du Cloudflare Access vor anderen Diensten hast, ist das ein Loch.

`extras/cloudflare-ufw.sh` beschränkt 80/443 auf die Cloudflare-Edge-Bereiche.
Das hilft nur, wenn devshare selbst ebenfalls über Cloudflare läuft — sonst
sperrst du es mit aus. Lies den Abschnitt im Skript, bevor du es einsetzt.

## Bekannte Grenzen

- **Ein GitHub-Konto, kein Rollenmodell.** Wer den Account hat, kommt überall
  durch. Dienste mit eigenen Nutzern brauchen ihre eigene Auth weiterhin.
- **Ein Hostname pro Dienst, kein Path-Routing.** Web-Apps mit absoluten Pfaden
  (`/static/...`) brechen unter einem Unterpfad.
- **Host-Validierung** mancher Frameworks (Django `ALLOWED_HOSTS`, Rails `hosts`,
  Vite) muss den Namen kennen. Bei Zufallsnamen also ein Muster wie
  `dev-*.example.com`.
- **Die TTL schützt vor Vergessen, nicht vor Absicht.** Ein Dienst, der
  weiterläuft, ist lokal weiter erreichbar — nur nicht mehr über die URL.
- Getestet auf Debian 13 mit nginx 1.26. Andere Distributionen sollten
  funktionieren, solange nginx und systemd vorhanden sind.

## Dateien

```
bin/devshare              CLI
nginx/devshare.conf       externer Einstieg: TLS, auth_request, Proxy zum Router
nginx/auth.conf           Login-Endpunkt auth.<domain>
nginx/router.conf         interner Router auf 127.0.0.1:8090
oauth2-proxy/             Login-Proxy, Anfrage-Seite, Allowlist-Beispiel
systemd/nginx-dev.service Router-Unit
extras/cloudflare-ufw.sh  optional: 80/443 nur für Cloudflare öffnen
install.sh                Einrichtung
```

Die Vorlagen enthalten `@DOMAIN@`, `@DOMAIN_RE@` und `@GITHUB_USER@`;
`install.sh` setzt sie ein. Wer lieber von Hand installiert, nimmt die Dateien
direkt und ersetzt die Platzhalter selbst.

## Lizenz

MIT, siehe [LICENSE](LICENSE).
