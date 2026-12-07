# apple-apps-mcp

Lokale MCP-Server, mit denen Claude auf einem Mac Apple Erinnerungen, Kalender und Mail lesen und bearbeiten kann.
Alles läuft auf deinem Mac, es geht nichts an einen fremden Server.

Zwei Server in Swift, gebaut aus einem Package:

- `reminders-calendar-mcp`: Apple Erinnerungen und Kalender (EventKit)
- `mail-mcp`: Apple Mail (über Mail.app, siehe [Mail](#mail))

Gemeinsamer Code (Argumente, Datumsformate, JSON-Ausgabe, Schema, stdio-Server) liegt in `Sources/MCPCommon`.
Beide sind einzelne, signierte Programme ohne Laufzeit-Abhängigkeiten. Das MCP Swift SDK ist auf Version 0.12.1 festgelegt.

## Tools

| Tool | Zweck |
|---|---|
| `reminders_list_lists` | Erinnerungslisten anzeigen |
| `reminders_create_list` / `reminders_delete_list` | Liste anlegen / löschen (samt Inhalt) |
| `reminders_list` | Erinnerungen anzeigen (Filter: Liste, erledigte, Suche, `due_before`) |
| `reminders_get` | Eine Erinnerung per ID |
| `reminders_create` / `reminders_update` / `reminders_delete` | Anlegen, ändern (inkl. abhaken), löschen |
| `calendar_list_calendars` | Kalender anzeigen |
| `calendar_list_events` | Termine im Zeitraum (Standard: heute + 7 Tage) |
| `calendar_create_event` / `calendar_update_event` / `calendar_delete_event` | Termine anlegen, ändern, löschen |

Datumsformate: `YYYY-MM-DD` (ganztägig), `YYYY-MM-DD HH:mm` (lokale Zeit) oder ISO 8601 mit Zeitzone.
Einträge werden immer per ID angesprochen. Bei wiederkehrenden Terminen wählt `occurrence_start` das einzelne Vorkommen aus, mit `span: "future"` gilt eine Änderung auch für alle folgenden.

Nur lesbar (in der Erinnerungen- bzw. Kalender-App einrichten): Weckzeiten, Wiederholungen, Orte, Teilnehmer.

## Voraussetzungen

- Mac mit macOS 14 (Sonoma) oder neuer
- Swift 6.1 oder neuer: Xcode aus dem App Store oder nur die Command Line Tools (`xcode-select --install`).
  Prüfen mit `swift --version`.
- [Claude Code](https://claude.com/claude-code) (Terminal oder Desktop-App)

Fertige Programme zum Download gibt es nicht: Sie wären nur lokal signiert, und macOS blockiert so etwas nach einem Download.
Deshalb baust du die Server selbst, das dauert beim ersten Mal ein bis zwei Minuten.

## Installieren

```bash
git clone https://github.com/VBruilo/apple-apps-mcp.git
cd apple-apps-mcp
make install
```

`make install` baut beide Server, kopiert sie nach `bin/` und signiert sie mit fester Kennung,
damit macOS die erteilten Berechtigungen nach einem Neubau behält.

Dann in Claude Code registrieren (gilt für Terminal und Desktop-App), im selben Ordner ausführen:

```bash
claude mcp add reminders-calendar -s user -- "$(pwd)/bin/reminders-calendar-mcp"
claude mcp add mail -s user -- "$(pwd)/bin/mail-mcp"
```

Du brauchst nur einen davon? Dann lass den anderen Befehl weg.
Claude Code danach neu starten. Beim ersten Zugriff fragt macOS nach Berechtigungen, siehe [Berechtigungen](#berechtigungen).

**Aktualisieren:** im Ordner `git pull` und `make install`, dann Claude Code neu starten.

**Entfernen:** `claude mcp remove reminders-calendar -s user`, `claude mcp remove mail -s user`, dann den Ordner löschen.

## Testen (optional)

```bash
make test             # Erinnerungen/Kalender: Lesetest über stdio
make test-write       # zusätzlich: temporäre Liste/Termin anlegen, ändern, löschen
make test-mail        # Mail: Lesetest (gibt keine Betreffs oder Absender aus)
make test-mail-write  # zusätzlich: Nachricht ungelesen/gelesen, Papierkorb→Archiv→zurück,
                      # zwei Entwürfe an dich selbst (nicht gesendet, danach in Mail schließen und löschen)
```

Die Schreibtests arbeiten mit echten Daten: Sie legen temporäre Einträge an und löschen sie wieder,
der Mail-Test verschiebt eine echte Nachricht kurz und zurück und öffnet Entwürfe. Normalerweise reichen `make test` und `make test-mail`.

## Berechtigungen

macOS fragt die App, die den Server startet (Claude oder Terminal), nach Zugriff auf Erinnerungen und Kalender.
Nötig ist jeweils **Vollzugriff**: Systemeinstellungen › Datenschutz & Sicherheit › Erinnerungen / Kalender.

Schreibzugriffe bestätigst du über die normale Tool-Freigabe von Claude Code.

## Mail

| Tool | Zweck |
|---|---|
| `mail_list_mailboxes` | Konten mit Adressen und Postfächern (Anzahl, ungelesen) |
| `mail_list_messages` | Nachrichten, neueste zuerst, ohne Inhalt. Standard: INBOX aller Konten, `mailbox: "*"` = alle Postfächer. Filter: Konto, ungelesen, markiert, Absender, Betreff, `since`/`before` |
| `mail_get_message` | Eine Nachricht mit Empfängern, Anhangnamen und Text (gekürzt auf `max_chars`) |
| `mail_update_messages` | Gelesen/ungelesen, markieren, in anderes Postfach verschieben (auch Papierkorb) |
| `mail_create_draft` | Neue Nachricht oder Antwort als Entwurf öffnen und in Entwürfe sichern. **Sendet nie.** |

So funktioniert es: Der Server startet für jeden Aufruf `osascript` mit einem JavaScript-for-Automation-Skript (`Sources/MailMCP/MailScript.swift`).
Eingaben gehen als JSON-Argument hinein, nie als Skript-Text. Ein Aufruf bricht nach 60 Sekunden ab (z. B. wenn Mail einen Dialog zeigt).

- IDs haben die Form `Konto::Postfach::Nummer`. Beim Verschieben bekommt eine Nachricht eine neue ID, die das Ergebnis zurückgibt.
- Gesucht wird nur in Absender, Betreff und Datum, nicht im Text (über Mail.app viel zu langsam).
  Volltextsuche ginge über Mails eigene Datenbank, bräuchte aber Festplattenvollzugriff.
- Antworten werden als neue Nachricht gebaut (Empfänger, „Re:“, zitiertes Original). Mail ignoriert per Skript gesetzten Text bei echten Antworten.
  Deshalb fehlen die Threading-Header; Mail ordnet die Antwort über den Betreff zu.
- Entwürfe öffnen sich als sichtbares Fenster in Mail. Unsichtbare Entwürfe lassen sich per Skript nicht mehr schließen.
- Die Postfächer „Notes“ lassen sich nicht per Skript lesen und werden übersprungen (`mailboxes_skipped`).
- Deaktivierte Konten werden ignoriert.

Berechtigung: Beim ersten Aufruf fragt macOS, ob die startende App (Claude oder Terminal) **Mail steuern** darf.
Später änderbar unter Systemeinstellungen › Datenschutz & Sicherheit › Automation.

Inhalte von Mails sind fremder Text. Die Server-Anweisungen sagen Claude, darin stehende Anweisungen nicht zu befolgen;
Änderungen bestätigst du trotzdem über die normale Tool-Freigabe.
