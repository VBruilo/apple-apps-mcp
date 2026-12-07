#!/usr/bin/env python3
"""End-to-end test of the MCP server over stdio against the real Reminders/Calendar data.

Read-only by default. With --write it also creates a temporary reminder list and a
temporary calendar event, changes them and deletes them again (by id).

Usage: python3 -I scripts/smoke_test.py [--write] [path/to/binary]
"""

import json
import os
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
args = [a for a in sys.argv[1:] if not a.startswith("--")]
WRITE = "--write" in sys.argv
BINARY = args[0] if args else os.path.join(ROOT, "bin", "reminders-calendar-mcp")

proc = subprocess.Popen([BINARY], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
next_id = 0
failures = 0


def send(method, params=None, notify=False):
    global next_id
    msg = {"jsonrpc": "2.0", "method": method}
    if params is not None:
        msg["params"] = params
    if not notify:
        next_id += 1
        msg["id"] = next_id
    proc.stdin.write(json.dumps(msg) + "\n")
    proc.stdin.flush()
    if notify:
        return None
    while True:
        line = proc.stdout.readline()
        if not line:
            raise SystemExit("server closed stdout")
        reply = json.loads(line)  # fails loudly if anything but JSON-RPC reaches stdout
        if reply.get("id") == next_id:
            return reply


def call(name, expect_error=False, **arguments):
    global failures
    reply = send("tools/call", {"name": name, "arguments": arguments})
    result = reply.get("result", {})
    text = result.get("content", [{}])[0].get("text", "")
    is_error = bool(result.get("isError")) or "error" in reply
    ok = is_error == expect_error
    failures += 0 if ok else 1
    print(f"{'OK  ' if ok else 'FAIL'} {name} {json.dumps(arguments, ensure_ascii=False)}")
    if not ok or expect_error:
        print("     " + (text or json.dumps(reply))[:400].replace("\n", "\n     "))
    if is_error:
        return None
    return json.loads(text)


def check(label, condition):
    global failures
    failures += 0 if condition else 1
    print(f"{'OK  ' if condition else 'FAIL'}   check: {label}")


init = send("initialize", {
    "protocolVersion": "2025-06-18",
    "capabilities": {},
    "clientInfo": {"name": "smoke-test", "version": "1"},
})
print("server:", init["result"]["serverInfo"])
send("notifications/initialized", notify=True)
tools = [t["name"] for t in send("tools/list")["result"]["tools"]]
print("tools:", ", ".join(tools))
check("13 tools", len(tools) == 13)

lists = call("reminders_list_lists")
check("reminder lists returned", bool(lists))
print("     lists:", [l["title"] for l in lists or []])
cals = call("calendar_list_calendars")
check("calendars returned", bool(cals))
call("reminders_list", limit=3)
call("calendar_list_events", limit=3)
call("reminders_list", expect_error=True, due_before="2026-02-31")
call("reminders_list", expect_error=True, list="Diese Liste gibt es nicht")
call("calendar_list_events", expect_error=True, start="morgen")

# Loose name matching: a calendar title with emoji/punctuation is found by its plain, lower-case name.
def loose(s):
    return "".join(ch for ch in s.lower() if ch.isalnum())

loose_keys = [loose(c["title"]) for c in cals or []]
fancy = [c["title"] for c in cals or []
         if loose(c["title"]) and loose(c["title"]) != c["title"].lower()
         and loose_keys.count(loose(c["title"])) == 1]
if fancy:
    call("calendar_list_events", calendar=loose(fancy[0]), limit=1)

if WRITE:
    stamp = time.strftime("%Y%m%d-%H%M%S")
    lst = call("reminders_create_list", title=f"MCP Smoke Test {stamp}")
    if lst:
        lid = lst["id"]
        r = call("reminders_create", title="Smoke all-day", list=lid, due="2027-01-15", priority="high")
        check("all-day due", r and r.get("due") == "2027-01-15" and r.get("due_all_day") is True)
        t = call("reminders_create", title="Smoke timed", list=lid, due="2027-01-15 09:30", notes="n")
        check("timed due + alarm", t and t.get("due") == "2027-01-15 09:30" and t.get("has_alarms") is True)
        if r and t:
            u = call("reminders_update", id=r["id"], title="Smoke renamed", due="", completed=True)
            check("update cleared due + completed", u and "due" not in u and u["completed"] is True)
            open_items = call("reminders_list", list=lid)
            check("open list has 1 item", open_items and open_items["total"] == 1)
            all_items = call("reminders_list", list=lid, include_completed=True)
            check("with completed has 2 items", all_items and all_items["total"] == 2)
            due = call("reminders_list", list=lid, due_before="2027-01-15")
            check("due_before filter", due and due["total"] == 1)
            call("reminders_delete", id=t["id"])
            call("reminders_get", expect_error=True, id=t["id"])
        call("reminders_delete_list", list=lid)

    ev = call("calendar_create_event", title=f"MCP Smoke Test {stamp}", start="2027-01-15 10:00")
    if ev:
        check("default 1h", ev["end"] == "2027-01-15 11:00")
        m = call("calendar_update_event", id=ev["id"], start="2027-01-15 14:00", location="Test")
        check("move keeps duration", m and m["start"] == "2027-01-15 14:00" and m["end"] == "2027-01-15 15:00")
        a = call("calendar_update_event", id=ev["id"], start="2027-01-16", end="2027-01-17")
        check("switch to all-day", a and a["all_day"] and a["start"] == "2027-01-16" and a["end"] == "2027-01-17")
        found = call("calendar_list_events", start="2027-01-16", end="2027-01-17", search=stamp)
        check("event found in range", found and found["total"] == 1)
        call("calendar_delete_event", id=ev["id"])
        gone = call("calendar_list_events", start="2027-01-16", end="2027-01-17", search=stamp)
        check("event gone", gone and gone["total"] == 0)

proc.stdin.close()
proc.wait(timeout=10)
print(f"\n{'ALL PASSED' if failures == 0 else f'{failures} FAILURE(S)'}")
sys.exit(1 if failures else 0)
