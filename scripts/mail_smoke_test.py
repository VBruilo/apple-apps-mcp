#!/usr/bin/env python3
"""End-to-end test of the mail MCP server over stdio against the real Mail.app.

Read-only by default. Prints counts and ids only, never subjects, senders or bodies.
With --write it also:
  - marks one already-read INBOX message unread and read again,
  - moves one message from the trash to Archive and back,
  - opens two draft windows in Mail (a new message to yourself and a reply to it). They are
    saved to Drafts and NOT sent; close them in Mail and delete them from Drafts afterwards.

Usage: python3 -I scripts/mail_smoke_test.py [--write] [path/to/binary]
"""

import json
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
args = [a for a in sys.argv[1:] if not a.startswith("--")]
WRITE = "--write" in sys.argv
BINARY = args[0] if args else os.path.join(ROOT, "bin", "mail-mcp")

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


def call(name, expect_error=False, show_error=True, **arguments):
    global failures
    reply = send("tools/call", {"name": name, "arguments": arguments})
    result = reply.get("result", {})
    text = result.get("content", [{}])[0].get("text", "")
    is_error = bool(result.get("isError")) or "error" in reply
    ok = is_error == expect_error
    failures += 0 if ok else 1
    shown = {k: (v if k in ("mailbox", "account", "limit", "unread_only", "since", "read", "move_to", "max_chars") else "…")
             for k, v in arguments.items()}
    print(f"{'OK  ' if ok else 'FAIL'} {name} {json.dumps(shown, ensure_ascii=False)}")
    if is_error and show_error:
        print("     " + (text or json.dumps(reply))[:300].replace("\n", "\n     "))
    if is_error:
        return None
    return json.loads(text)


def check(cond, label):
    global failures
    failures += 0 if cond else 1
    print(f"{'OK  ' if cond else 'FAIL'}   check: {label}")


send("initialize", {"protocolVersion": "2025-03-26", "capabilities": {},
                    "clientInfo": {"name": "mail-smoke-test", "version": "1"}})
send("notifications/initialized", notify=True)
tools = [t["name"] for t in send("tools/list")["result"]["tools"]]
print("tools:", ", ".join(tools))

accounts = call("mail_list_mailboxes") or []
check(len(accounts) > 0, "accounts returned")
for a in accounts:
    print(f"     {a['account']}: {len(a['mailboxes'])} mailboxes")

inbox = call("mail_list_messages", limit=5)
check(inbox is not None and "messages" in inbox, "inbox listing returned")
if inbox:
    print(f"     {inbox['total_matches']} matches in {inbox['mailboxes_scanned']} inboxes")
    dates = [m["date"] for m in inbox["messages"]]
    check(dates == sorted(dates, reverse=True), "newest first")

everything = call("mail_list_messages", mailbox="*", limit=3)
if everything:
    print(f"     {everything['total_matches']} messages in {everything['mailboxes_scanned']} mailboxes")

call("mail_list_messages", mailbox="*", since="2026-12-01", limit=3)

first = (inbox or {}).get("messages", [None])[0] if inbox and inbox["messages"] else None
if first:
    msg = call("mail_get_message", id=first["id"], max_chars=200)
    check(msg is not None and msg["id"] == first["id"] and len(msg["body"]) <= 200, "get_message by id, body cut")

# Errors must be clean tool errors.
call("mail_list_messages", expect_error=True, mailbox="Diesen Ordner gibt es nicht")
call("mail_list_messages", expect_error=True, account="Kein Konto")
call("mail_list_messages", expect_error=True, since="morgen")
call("mail_get_message", expect_error=True, id="kaputt")
call("mail_get_message", expect_error=True, id="iCloud::INBOX::999999999")
call("mail_update_messages", expect_error=True, ids=[])
call("mail_create_draft", expect_error=True, subject="ohne Empfänger")

if WRITE:
    own = accounts[0]["addresses"][0] if accounts and accounts[0]["addresses"] else None
    acct = accounts[0]["account"] if accounts else None

    read_one = call("mail_list_messages", account=acct, limit=50)
    target = next((m for m in (read_one or {}).get("messages", []) if m["read"]), None)
    if target:
        r = call("mail_update_messages", ids=[target["id"]], read=False)
        check(r and r[0]["read"] is False, "marked unread")
        r = call("mail_update_messages", ids=[target["id"]], read=True)
        check(r and r[0]["read"] is True, "marked read again")

    trash_name = next((b["path"] for b in accounts[0]["mailboxes"]
                       if b["path"] in ("Deleted Messages", "Trash", "Deleted Items")), None)
    trash = call("mail_list_messages", account=acct, mailbox=trash_name, limit=1) if trash_name else None
    if trash and trash["messages"]:
        tid = trash["messages"][0]["id"]
        moved = call("mail_update_messages", ids=[tid], move_to="Archive")
        new_id = moved[0].get("id") if moved else None
        check(bool(new_id) and "::Archive::" in new_id, "moved to Archive, new id returned")
        if new_id:
            back = call("mail_update_messages", ids=[new_id], move_to=trash_name)
            check(bool(back and back[0].get("id")), "moved back to trash")

    if own:
        d = call("mail_create_draft", to=[own], subject="[mail-mcp test] bitte schließen",
                 body="Testentwurf vom Smoke-Test. Nicht gesendet.")
        check(d is not None and d["to"] == [own], "new draft addressed to own address")

        # Reply to that test draft (from and to yourself), so no one else is ever addressed.
        drafts_name = next((b["path"] for b in accounts[0]["mailboxes"] if b["path"] == "Drafts"), None)
        drafts = call("mail_list_messages", account=acct, mailbox=drafts_name, subject="[mail-mcp test]", limit=1)
        if drafts and drafts["messages"]:
            rep = call("mail_create_draft", reply_to_id=drafts["messages"][0]["id"],
                       body="[mail-mcp test] Antwortentwurf, bitte schließen")
            check(rep is not None and rep["subject"].lower().startswith("re:"), "reply draft created")
            check(rep is not None and rep["to"] == [own], "reply addressed only to own address")
    print("     Two draft windows are open in Mail now (not sent). Close them and delete them from Drafts.")

proc.stdin.close()
proc.wait(timeout=10)
print("\nALL PASSED" if failures == 0 else f"\n{failures} FAILED")
sys.exit(1 if failures else 0)
