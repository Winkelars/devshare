# Fehlersuche

## Ich bekomme einen Redirect zu GitHub, aber danach eine Fehlerseite

Die GitHub-OAuth-App fehlt oder die Daten stimmen nicht.

```bash
grep -c CHANGEME /opt/devshare/.env     # muss 0 sein
docker compose -f /opt/devshare/docker-compose.yml logs --tail=20
```

Häufige Ursachen:

| Meldung bei GitHub | Ursache |
| --- | --- |
| `redirect_uri_mismatch` | Callback in der OAuth-App ≠ `https://auth.<domain>/oauth2/callback` |
| `The client_id is not valid` | Client-ID falsch kopiert |
| `bad verification code` | Secret falsch, oder die App wurde neu erzeugt |

Nach einer Änderung an `.env` den Proxy neu starten:

```bash
cd /opt/devshare && docker compose up -d --force-recreate
```

## 502 Bad Gateway

Das Backend lauscht nicht auf dem Port, den devshare eingetragen hat.

```bash
devshare list
ss -tln | grep <port>
```

devshare warnt beim Anlegen, wenn nichts lauscht — die URL wird trotzdem
angelegt. Sobald der Dienst startet, funktioniert sie ohne weiteres Zutun.

## 404 „Kein Dienst fuer diesen Host konfiguriert"

Der Hostname steht nicht in `/etc/nginx-dev/routes.map`. Prüfen:

```bash
devshare list
curl -s -H "Host: dev-xyz.<domain>" http://127.0.0.1:8090/
```

Meist ein Tippfehler oder eine bereits abgelaufene Freigabe.

## nginx lässt sich nicht neu laden

```bash
nginx -t
nginx -t -c /etc/nginx-dev/nginx.conf
```

Der zweite Aufruf prüft nur den Router. Der erste prüft den Haupt-nginx,
inklusive `devshare.conf` — dort scheitert es fast immer am fehlenden
Zertifikat:

```
cannot load certificate "/etc/letsencrypt/live/<domain>/fullchain.pem"
```

Dann fehlt das Wildcard-Zertifikat, siehe README.

## TLS-Fehler im Browser (Zertifikat gilt nicht für den Namen)

Das Zertifikat muss `*.<domain>` enthalten, nicht nur `<domain>`:

```bash
openssl x509 -in /etc/letsencrypt/live/<domain>/fullchain.pem -noout -ext subjectAltName
```

Steht dort nur `DNS:<domain>`, wurde ohne `-d '*.<domain>'` angefordert.

## Eine Freigabe verschwindet nicht

Prüfen, ob der Timer noch existiert:

```bash
systemctl list-timers 'devshare-*' --all
```

Von Hand entfernen:

```bash
devshare rm <name>
```

Falls der Eintrag in `routes.map` steht, aber `devshare list` ihn nicht kennt
(verwaister Zustand nach manuellem Eingriff):

```bash
sudo sed -i '\|^dev-<name>\.<domain>[[:space:]]|d' /etc/nginx-dev/routes.map
sudo systemctl reload nginx-dev
```

## Nach einem Serverneustart funktioniert nichts

```bash
systemctl status nginx-dev
docker compose -f /opt/devshare/docker-compose.yml ps
systemctl status nginx
```

`nginx-dev` und der Proxy-Container haben `restart`-Policies und sollten von
selbst hochkommen. Die Ablauf-Timer transienter Freigaben überleben einen
Reboot ebenfalls — eine Freigabe kann also direkt nach dem Start schon
verschwunden sein, wenn ihre Zeit abgelaufen ist.

## Zwei Instanzen, zwei Konfigurationen — was liegt wo?

| Frage | Datei |
| --- | --- |
| TLS, Login, Weiterleitung | `/etc/nginx/sites-available/devshare` |
| Host → Backend | `/etc/nginx-dev/routes.map` |
| Router selbst | `/etc/nginx-dev/nginx.conf` |
| Login-Proxy | `/opt/devshare/docker-compose.yml` |
| Zugangsdaten | `/opt/devshare/.env` |
