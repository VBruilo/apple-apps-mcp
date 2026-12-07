BIN := bin/reminders-calendar-mcp

.PHONY: install test test-write clean

# Build release, copy to a stable path and sign with a fixed identifier,
# so macOS keeps the granted Reminders/Calendar permissions across rebuilds.
install:
	swift build -c release
	mkdir -p bin
	cp "$$(swift build -c release --show-bin-path)/reminders-calendar-mcp" $(BIN)
	codesign -s - -f --identifier local.reminders-calendar-mcp $(BIN)

# Read-only end-to-end test over stdio.
test:
	python3 -I scripts/smoke_test.py

# Also creates, changes and deletes a temporary list, reminders and an event.
test-write:
	python3 -I scripts/smoke_test.py --write

clean:
	rm -rf .build bin
