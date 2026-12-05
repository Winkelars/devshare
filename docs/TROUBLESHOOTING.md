# Fehlersuche

Alle Pfade beziehen sich auf `/opt/devshare`, das Installationsverzeichnis
des Installers.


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

## „Be careful! The redirect_uri is not associated with this application"

GitHub zeigt das **nach** dem Login. Es bedeutet: die Callback-URL, die
devshare schickt, steht nicht (exakt) in der OAuth-App.

Was devshare schickt, zeigt:

```bash
devshare doctor
```

Es muss genau das dort stehen:

```
https://auth.<domain>/oauth2/callback
```

Häufige Abweichungen, die GitHub als Fehler wertet:

| Abweichung | Beispiel |
| --- | --- |
| Port angegeben | `https://auth.<domain>:1337/oauth2/callback` |
| Schrägstrich am Ende | `…/oauth2/callback/` |
| falscher Host | `https://dev.<domain>/…` oder `auth.dev.<domain>` |
| http statt https | `http://auth.<domain>/…` |
| Feld leer gelassen | gar keine Callback-URL eingetragen |
| nicht gespeichert | Feld ausgefüllt, aber „Update application" nicht geklickt |

Die *Homepage URL* ist ein anderes Feld — sie wird für diesen Fehler nicht
geprüft.

## Nach dem Login lande ich auf auth.<domain> statt auf der Freigabe

Die Rückleitung nach dem Login kommt aus `X-Auth-Request-Redirect`. Steht dort
nur ein Pfad (`/`), löst oauth2-proxy ihn relativ zum Host des Callbacks auf —
also gegen `auth.<domain>`. Richtig ist die absolute URL:

```nginx
proxy_set_header X-Auth-Request-Redirect $scheme://$host$request_uri;
```

Prüfen lässt sich das ohne Login über die Größe der Redirect-Antwort: der
State wächst mit der Länge des angefragten Pfads.

```bash
for p in / /abc; do
  curl -sk -o /dev/null -w "$p %{size_download}\n" \
    --resolve "dev-test.<domain>:443:127.0.0.1" "https://dev-test.<domain>$p"
done
```

Bleiben die Werte gleich, fehlt die URL im Header.

## Es wird zweimal nach dem Port gefragt

Behoben. Ursache war die Reihenfolge: der Port wurde interaktiv gelesen, danach
erhöhte sich das Skript per `sudo` — wobei nur die Kommandozeilenargumente
mitgehen, nicht die eingegebene Antwort. Der erhöhte Prozess fragte deshalb
erneut.

Seit dem Fix wird vor dem Parsen erhöht, es gibt also genau eine Abfrage.
Betroffen waren nur Aufrufe ohne `sudo`, bei denen der Port fehlte.

## „Bitte mit sudo aufrufen"

So gewollt. `devshare` eskaliert nicht selbst — wer nach `/etc` schreibt,
soll das ausdrücklich tun. Lesende Befehle (`list`) brauchen kein root.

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

## „missing github user" nach dem Login

Der GitHub-Login hat funktioniert, aber das Konto steht nicht in der Allowlist.

```bash
devshare allow list
sudo devshare allow add <login>
```

Prüfen, ob der Name exakt stimmt (Groß-/Kleinschreibung ist egal, der Login
selbst nicht).

## Jeder GitHub-Account kommt rein

Die Allowlist ist leer. oauth2-proxy wertet das als „keine Einschränkung",
nicht als „niemand".

```bash
grep OAUTH2_PROXY_GITHUB_USER /opt/devshare/.env
devshare allow list
```

`devshare` schreibt bei leerer Liste den Platzhalter `__niemand__` — steht in
`.env` ein leerer Wert, wurde die Datei von Hand bearbeitet.

## Nach 8 Stunden fliegt jeder raus

In der GitHub-OAuth-App ist **„Expire user access tokens"** aktiv. GitHub
Tokens laufen dann nach 8 Stunden ab, und oauth2-proxy kann sie für GitHub
**nicht** erneuern (GitHub ist OAuth2, nicht OIDC — der Provider kennt kein
`RefreshSession`). `--cookie-refresh` prüft den Token nur erneut, es erneuert
ihn nicht.

Lösung: Häkchen in der OAuth-App entfernen. Die Session-Lebensdauer regelt
dann `--cookie-expire` (12 h, verlängert sich bei Nutzung).

## Kein Push bei neuen Zugriffsanfragen

```bash
docker compose -f /opt/devshare/docker-compose.yml logs request --tail=20
```

Häufigste Ursachen:

| Meldung | Ursache |
| --- | --- |
| `ntfy fehlgeschlagen: HTTP Error 403` | `DEVSHARE_NTFY_URL` fehlt in `.env`, oder Cloudflare blockt den User-Agent (Fehler 1010) |
| `ntfy fehlgeschlagen: URLError` | Host nicht erreichbar, DNS im Container |

Die Anfrage wird auch ohne Push gespeichert — `devshare requests` zeigt sie.

## Anfrage-Seite liefert 502

```bash
docker compose -f /opt/devshare/docker-compose.yml ps
```

Der Container `dev-access-request` lauscht auf `127.0.0.1:8089`. Läuft er nicht,
gibt nginx 502.
