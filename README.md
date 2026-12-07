# reminders-calendar-mcp

Lokaler MCP-Server für Apple Erinnerungen und Kalender (EventKit), geschrieben in Swift.
Ein einzelnes, signiertes Programm ohne Laufzeit-Abhängigkeiten. Das MCP Swift SDK ist auf Version 0.12.1 festgelegt.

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

## Bauen und installieren

```bash
make install      # baut, kopiert nach bin/ und signiert mit fester Kennung
make test         # Lesetest über stdio
make test-write   # zusätzlich: temporäre Liste/Termin anlegen, ändern, löschen
```

Registrieren in Claude Code (gilt für Terminal und Desktop-App):

```bash
claude mcp add reminders-calendar -s user -- /Users/vbruilo/Coding/private/reminders_cal_mcp/bin/reminders-calendar-mcp
```

## Berechtigungen

macOS fragt die App, die den Server startet (Claude oder Terminal), nach Zugriff auf Erinnerungen und Kalender.
Nötig ist jeweils **Vollzugriff**: Systemeinstellungen › Datenschutz & Sicherheit › Erinnerungen / Kalender.

Schreibzugriffe bestätigst du über die normale Tool-Freigabe von Claude Code.
