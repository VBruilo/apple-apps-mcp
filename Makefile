BIN := bin/reminders-calendar-mcp
MAIL_BIN := bin/mail-mcp

.PHONY: install test test-write test-mail test-mail-write clean

# Build release, copy to a stable path and sign with a fixed identifier,
# so macOS keeps the granted permissions across rebuilds.
install:
	swift build -c release
	mkdir -p bin
	rm -f $(BIN) $(MAIL_BIN)
	cp "$$(swift build -c release --show-bin-path)/reminders-calendar-mcp" $(BIN)
	codesign -s - -f --identifier local.reminders-calendar-mcp $(BIN)
	cp "$$(swift build -c release --show-bin-path)/mail-mcp" $(MAIL_BIN)
	codesign -s - -f --identifier local.mail-mcp $(MAIL_BIN)

# Read-only end-to-end test over stdio.
test:
	python3 -I scripts/smoke_test.py

# Also creates, changes and deletes a temporary list, reminders and an event.
test-write:
	python3 -I scripts/smoke_test.py --write

# Read-only test of the mail server. Prints no subjects or senders.
test-mail:
	python3 -I scripts/mail_smoke_test.py

# Also opens a draft to yourself in Mail (not sent) and marks one message unread and read again.
test-mail-write:
	python3 -I scripts/mail_smoke_test.py --write

clean:
	rm -rf .build bin
