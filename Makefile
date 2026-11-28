PREFIX ?= $(HOME)/.local/bin
SWIFTC ?= swiftc
SWIFTFLAGS = -O

.PHONY: all build install clean uninstall install-terminalclip refresh-terminalclip uninstall-terminalclip test-terminalclip build-runnerpulse install-runnerpulse refresh-runnerpulse test-runnerpulse uninstall-runnerpulse install-runnerpulse-observer uninstall-runnerpulse-observer

all: build

bin:
	mkdir -p bin

bin/menumeter: tools/menumeter/menumeter.swift | bin
	$(SWIFTC) $(SWIFTFLAGS) -framework AppKit -framework IOKit tools/menumeter/menumeter.swift -o bin/menumeter

.PHONY: build-menumeter test-menumeter refresh-menumeter

build-menumeter: bin/menumeter

test-menumeter: | bin
	$(SWIFTC) -typecheck -framework AppKit -framework IOKit tools/menumeter/menumeter.swift
	$(SWIFTC) -D MENUMETER_TEST -framework AppKit -framework IOKit tools/menumeter/menumeter.swift -o bin/menumeter-tests
	./bin/menumeter-tests

# Rebuild and restart only MenuMeter, without reinstalling unrelated utilities.
refresh-menumeter:
	$(MAKE) -B build-menumeter
	mkdir -p $(PREFIX)
	install -m 755 bin/menumeter $(PREFIX)/menumeter
	cp tools/menumeter/menumeter.swift $(PREFIX)/menumeter.swift
	@pkill -x menumeter 2>/dev/null || true
	@sleep 1
	@nohup $(PREFIX)/menumeter >/dev/null 2>&1 </dev/null &
	@echo "✓ MenuMeter refreshed (v4.3)"

bin/TerminalClip.app/Contents/MacOS/TerminalClip: tools/terminalclip/terminalclip.swift tools/terminalclip/Info.plist | bin
	mkdir -p bin/TerminalClip.app/Contents/MacOS
	$(SWIFTC) $(SWIFTFLAGS) -framework AppKit -framework ApplicationServices -framework Carbon tools/terminalclip/terminalclip.swift -o bin/TerminalClip.app/Contents/MacOS/TerminalClip
	cp tools/terminalclip/Info.plist bin/TerminalClip.app/Contents/Info.plist
	-codesign --force --sign - bin/TerminalClip.app

build: bin/menumeter bin/TerminalClip.app/Contents/MacOS/TerminalClip bin/RunnerPulse.app/Contents/MacOS/RunnerPulse bin/DisplayPulse.app/Contents/MacOS/DisplayPulse bin/LLMPulse.app/Contents/MacOS/LLMPulse

install-terminalclip: bin/TerminalClip.app/Contents/MacOS/TerminalClip
	mkdir -p $(HOME)/.local/opt
	rm -rf $(HOME)/.local/opt/TerminalClip.app
	ditto bin/TerminalClip.app $(HOME)/.local/opt/TerminalClip.app
	@echo "✓ TerminalClip installed to $(HOME)/.local/opt/TerminalClip.app"

# Force a clean rebuild and reopen the exact app bundle from this repository.
# This prevents the menu-bar icon from continuing to run an older version.
refresh-terminalclip:
	$(MAKE) -B bin/TerminalClip.app/Contents/MacOS/TerminalClip
	@pkill -x TerminalClip 2>/dev/null || true
	@sleep 1
	$(MAKE) install-terminalclip
	@open -n "$(HOME)/.local/opt/TerminalClip.app"
	@echo "✓ TerminalClip refreshed and reopened: $(HOME)/.local/opt/TerminalClip.app"
	@echo "  The redesigned popover shows v0.2 beside the title."

test-terminalclip: | bin
	$(SWIFTC) -D TERMINALCLIP_TEST tools/terminalclip/terminalclip.swift tools/terminalclip/tests/main.swift -o bin/terminalclip-tests
	./bin/terminalclip-tests
	@if [ "$$(uname -s)" = Darwin ]; then $(SWIFTC) -typecheck -framework AppKit -framework ApplicationServices -framework Carbon tools/terminalclip/terminalclip.swift; fi

install: build
	mkdir -p $(PREFIX)
	install -m 755 bin/menumeter $(PREFIX)/menumeter
	cp tools/menumeter/menumeter.swift $(PREFIX)/menumeter.swift
	@echo "✓ MenuMeter installed to $(PREFIX)/menumeter"
	$(MAKE) install-terminalclip
	$(MAKE) install-runnerpulse
	$(MAKE) install-displaypulse
	$(MAKE) install-llmpulse

uninstall-terminalclip:
	-pkill -x TerminalClip 2>/dev/null
	-launchctl bootout gui/$$(id -u)/com.terminalclip.local >/dev/null 2>&1
	rm -f $(HOME)/Library/LaunchAgents/com.terminalclip.local.plist
	rm -rf $(HOME)/.local/opt/TerminalClip.app
	@echo "✓ TerminalClip removed (Zsh configuration left untouched)"

uninstall: uninstall-terminalclip uninstall-runnerpulse uninstall-displaypulse uninstall-llmpulse
	pkill -x menumeter 2>/dev/null || true
	rm -f $(PREFIX)/menumeter
	rm -f $(PREFIX)/menumeter.swift
	rm -f $(HOME)/Library/LaunchAgents/com.user.menumeter.plist
	@echo "✓ MenuMeter uninstalled"

clean:
	rm -rf bin

# RunnerPulse: native AppKit + SwiftUI menu bar utility.
bin/RunnerPulse.app/Contents/MacOS/RunnerPulse: tools/runnerpulse/runnerpulse.swift tools/runnerpulse/Info.plist | bin
	mkdir -p bin/RunnerPulse.app/Contents/MacOS
	$(SWIFTC) -parse-as-library $(SWIFTFLAGS) -framework AppKit -framework SwiftUI -framework Security tools/runnerpulse/runnerpulse.swift -o bin/RunnerPulse.app/Contents/MacOS/RunnerPulse
	cp tools/runnerpulse/Info.plist bin/RunnerPulse.app/Contents/Info.plist
	-codesign --force --sign - bin/RunnerPulse.app

build-runnerpulse: bin/RunnerPulse.app/Contents/MacOS/RunnerPulse

install-runnerpulse: build-runnerpulse
	mkdir -p $(HOME)/.local/opt
	rm -rf $(HOME)/.local/opt/RunnerPulse.app
	ditto bin/RunnerPulse.app $(HOME)/.local/opt/RunnerPulse.app
	@echo "✓ RunnerPulse installed to $(HOME)/.local/opt/RunnerPulse.app"

refresh-runnerpulse:
	$(MAKE) -B build-runnerpulse
	@pkill -x RunnerPulse 2>/dev/null || true
	$(MAKE) install-runnerpulse
	@open -n "$(HOME)/.local/opt/RunnerPulse.app"

test-runnerpulse: | bin
	@# Prevent Xcode-only SwiftUI @State macros from breaking Command Line Tools builds.
	@if grep -Eq '^[[:space:]]*@State([[:space:]]|\(|$)' tools/runnerpulse/runnerpulse.swift; then \
		echo 'RunnerPulse compatibility check failed: @State requires SwiftUIMacros on newer macOS SDKs; use @Published + @ObservedObject.' >&2; \
		exit 1; \
	fi
	$(SWIFTC) -D RUNNERPULSE_TEST tools/runnerpulse/runnerpulse.swift tools/runnerpulse/tests/main.swift -o bin/runnerpulse-tests
	./bin/runnerpulse-tests
	@if [ "$$(uname -s)" = Darwin ]; then $(MAKE) build-runnerpulse; fi

uninstall-runnerpulse:
	-pkill -x RunnerPulse 2>/dev/null
	rm -rf $(HOME)/.local/opt/RunnerPulse.app
	@echo "✓ RunnerPulse removed (Keychain entry retained; remove token in app first)"

# Passive observer is a separate login LaunchAgent. Does not start or stop CI runners.
install-runnerpulse-observer:
	/bin/bash tools/runnerpulse/install-observer.sh

uninstall-runnerpulse-observer:
	-launchctl bootout gui/$$(id -u)/com.daniele.runnerpulse.observer >/dev/null 2>&1
	rm -f "$(HOME)/Library/LaunchAgents/com.daniele.runnerpulse.observer.plist"
	@echo "✓ Passive observer removed; GitHub runner services untouched"

# DisplayPulse: one-file native AppKit brightness control, optional m1ddc for hardware DDC/CI.
.PHONY: build-displaypulse install-displaypulse refresh-displaypulse test-displaypulse uninstall-displaypulse enable-displaypulse-login disable-displaypulse-login status-displaypulse-login

bin/DisplayPulse.app/Contents/MacOS/DisplayPulse: tools/displaypulse/displaypulse.swift tools/displaypulse/Info.plist tools/displaypulse/build-icon.sh tools/displaypulse/assets/DisplayPulse.webp | bin
	mkdir -p bin/DisplayPulse.app/Contents/MacOS
	$(SWIFTC) -parse-as-library $(SWIFTFLAGS) -framework AppKit tools/displaypulse/displaypulse.swift -o bin/DisplayPulse.app/Contents/MacOS/DisplayPulse
	cp tools/displaypulse/Info.plist bin/DisplayPulse.app/Contents/Info.plist
	@/bin/bash tools/displaypulse/build-icon.sh
	-codesign --force --sign - bin/DisplayPulse.app

build-displaypulse: bin/DisplayPulse.app/Contents/MacOS/DisplayPulse

install-displaypulse: build-displaypulse
	mkdir -p $(HOME)/.local/opt
	rm -rf $(HOME)/.local/opt/DisplayPulse.app
	ditto bin/DisplayPulse.app $(HOME)/.local/opt/DisplayPulse.app
	@echo "✓ DisplayPulse installed to $(HOME)/.local/opt/DisplayPulse.app"

refresh-displaypulse:
	$(MAKE) -B build-displaypulse
	@pkill -x DisplayPulse 2>/dev/null || true
	$(MAKE) install-displaypulse
	@open -n "$(HOME)/.local/opt/DisplayPulse.app"

test-displaypulse: build-displaypulse
	$(SWIFTC) -parse-as-library -D DISPLAYPULSE_TEST -framework AppKit tools/displaypulse/displaypulse.swift -o bin/displaypulse-probe-tests
	@bin/displaypulse-probe-tests --self-test
	@bin/DisplayPulse.app/Contents/MacOS/DisplayPulse --help | grep -q "brightness controller"
	@plutil -lint bin/DisplayPulse.app/Contents/Info.plist
	@/bin/bash -n tools/displaypulse/build-icon.sh
	@test -s bin/DisplayPulse.app/Contents/Resources/DisplayPulse.icns
	@# iconutil successfully built the container; test the resource exists and plist points to it.
	@test "$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' bin/DisplayPulse.app/Contents/Info.plist)" = "DisplayPulse.icns"
	@/bin/bash -n tools/displaypulse/login-item.sh
	@temp=$$(mktemp); trap 'rm -f "$$temp"' EXIT; \
		/bin/bash tools/displaypulse/login-item.sh render "$$temp"; \
		test "$$(/usr/libexec/PlistBuddy -c 'Print :Label' "$$temp")" = "com.daniele.displaypulse"; \
		test "$$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$$temp")" = "/usr/bin/open"; \
		test "$$(/usr/libexec/PlistBuddy -c 'Print :RunAtLoad' "$$temp")" = "true"; \
		test "$$(/usr/libexec/PlistBuddy -c 'Print :LimitLoadToSessionType' "$$temp")" = "Aqua"; \
		echo "DisplayPulse login item plist validation passed."

# Login-only launch: no sudo, no persistent shell or background polling.
# Explicit opt-in: installing the app alone does not modify login settings.
enable-displaypulse-login: install-displaypulse
	@/bin/bash tools/displaypulse/login-item.sh enable

disable-displaypulse-login:
	@/bin/bash tools/displaypulse/login-item.sh disable

status-displaypulse-login:
	@/bin/bash tools/displaypulse/login-item.sh status

uninstall-displaypulse:
	@/bin/bash tools/displaypulse/login-item.sh disable
	-pkill -x DisplayPulse 2>/dev/null
	rm -rf $(HOME)/.local/opt/DisplayPulse.app
	@echo "✓ DisplayPulse uninstalled"

# PortPulse: TCP listener monitor; macOS AppKit app that lives only in the menu bar.
.PHONY: build-portpulse install-portpulse refresh-portpulse test-portpulse uninstall-portpulse enable-portpulse-login disable-portpulse-login status-portpulse-login

bin/PortPulse.app/Contents/MacOS/PortPulse: tools/portpulse/portpulse.swift tools/portpulse/Info.plist | bin
	mkdir -p bin/PortPulse.app/Contents/MacOS
	$(SWIFTC) -parse-as-library $(SWIFTFLAGS) -framework AppKit tools/portpulse/portpulse.swift -o bin/PortPulse.app/Contents/MacOS/PortPulse
	cp tools/portpulse/Info.plist bin/PortPulse.app/Contents/Info.plist
	-codesign --force --sign - bin/PortPulse.app

build-portpulse: bin/PortPulse.app/Contents/MacOS/PortPulse

install-portpulse: build-portpulse
	mkdir -p $(HOME)/.local/opt
	rm -rf $(HOME)/.local/opt/PortPulse.app
	ditto bin/PortPulse.app $(HOME)/.local/opt/PortPulse.app
	@echo "✓ PortPulse installed to $(HOME)/.local/opt/PortPulse.app"

refresh-portpulse:
	$(MAKE) -B build-portpulse
	@pkill -x PortPulse 2>/dev/null || true
	$(MAKE) install-portpulse
	@open -n "$(HOME)/.local/opt/PortPulse.app"

test-portpulse: | bin
	$(SWIFTC) -parse-as-library -D PORTPULSE_TEST tools/portpulse/portpulse.swift tools/portpulse/tests/main.swift -o bin/portpulse-tests
	./bin/portpulse-tests
	@/bin/bash -n tools/portpulse/login-item.sh
	@if [ "$$(uname -s)" = Darwin ]; then \
		$(MAKE) -B build-portpulse; \
		plutil -lint bin/PortPulse.app/Contents/Info.plist; \
		test -x bin/PortPulse.app/Contents/MacOS/PortPulse; \
		bin/PortPulse.app/Contents/MacOS/PortPulse --list > /dev/null; \
		bin/PortPulse.app/Contents/MacOS/PortPulse --status-icon-test; \
		bin/PortPulse.app/Contents/MacOS/PortPulse --origin-smoke; \
		test "$$(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' bin/PortPulse.app/Contents/Info.plist)" = "true"; \
		temp=$$(mktemp); trap 'rm -f "$$temp"' EXIT; \
		/bin/bash tools/portpulse/login-item.sh render "$$temp"; \
		test "$$(/usr/libexec/PlistBuddy -c 'Print :Label' "$$temp")" = "com.daniele.portpulse"; \
		test "$$(/usr/libexec/PlistBuddy -c 'Print :RunAtLoad' "$$temp")" = "true"; \
	fi

enable-portpulse-login: install-portpulse
	@/bin/bash tools/portpulse/login-item.sh enable

disable-portpulse-login:
	@/bin/bash tools/portpulse/login-item.sh disable

status-portpulse-login:
	@/bin/bash tools/portpulse/login-item.sh status

uninstall-portpulse:
	@/bin/bash tools/portpulse/login-item.sh disable
	-pkill -x PortPulse 2>/dev/null || true
	rm -rf $(HOME)/.local/opt/PortPulse.app
	@echo "✓ PortPulse uninstalled"

build: bin/PortPulse.app/Contents/MacOS/PortPulse
install: install-portpulse
uninstall: uninstall-portpulse


# LLMPulse: native Swift macOS menu bar; native vendor CLI adapters; no SDKs.
.PHONY: build-llmpulse test-llmpulse install-llmpulse refresh-llmpulse uninstall-llmpulse

LLMPULSE_SOURCES = tools/llmpulse/QuotaCore.swift tools/llmpulse/QuotaPresentation.swift tools/llmpulse/QuotaRuntime.swift tools/llmpulse/ClaudeStatusLineManager.swift tools/llmpulse/llmpulse.swift

# Match LSMinimumSystemVersion in tools/llmpulse/Info.plist; do not rely on
# the SDK/compiler default (e.g. a newer local Xcode can emit a macOS 26 binary).
LLMPULSE_DEPLOYMENT_TARGET = 13.0
LLMPULSE_SWIFT_TARGET = $(shell uname -m)-apple-macosx$(LLMPULSE_DEPLOYMENT_TARGET)

bin/LLMPulse.app/Contents/MacOS/LLMPulse: $(LLMPULSE_SOURCES) tools/llmpulse/Info.plist | bin
	mkdir -p bin/LLMPulse.app/Contents/MacOS
	$(SWIFTC) -parse-as-library $(SWIFTFLAGS) -target $(LLMPULSE_SWIFT_TARGET) -framework AppKit -framework SwiftUI -framework Combine $(LLMPULSE_SOURCES) -o bin/LLMPulse.app/Contents/MacOS/LLMPulse
	$(SWIFTC) -parse-as-library $(SWIFTFLAGS) -target $(LLMPULSE_SWIFT_TARGET) tools/llmpulse/QuotaCore.swift tools/llmpulse/QuotaRuntime.swift tools/llmpulse/ingest.swift -o bin/LLMPulse.app/Contents/MacOS/LLMPulseIngest
	cp tools/llmpulse/Info.plist bin/LLMPulse.app/Contents/Info.plist
	codesign --force --sign - bin/LLMPulse.app

build-llmpulse: bin/LLMPulse.app/Contents/MacOS/LLMPulse
	@/bin/bash tools/llmpulse/check-compatibility.sh bin/LLMPulse.app

test-llmpulse: | bin
	@/bin/bash -n tools/llmpulse/login-item.sh
	@/bin/bash -n tools/llmpulse/check-compatibility.sh
	@/bin/bash -n tools/llmpulse/tests/native-check.sh
	$(SWIFTC) tools/llmpulse/QuotaCore.swift tools/llmpulse/tests/main.swift -o bin/llmpulse-tests
	./bin/llmpulse-tests
	$(SWIFTC) tools/llmpulse/QuotaCore.swift tools/llmpulse/QuotaPresentation.swift tools/llmpulse/tests/presentation/main.swift -o bin/llmpulse-presentation-tests
	./bin/llmpulse-presentation-tests
	$(SWIFTC) tools/llmpulse/ClaudeStatusLineManager.swift tools/llmpulse/tests/claude-connection/main.swift -o bin/llmpulse-claude-connection-tests
	./bin/llmpulse-claude-connection-tests
	@/bin/bash tools/llmpulse/tests/native-check.sh

install-llmpulse: build-llmpulse
	mkdir -p $(HOME)/.local/opt
	rm -rf $(HOME)/.local/opt/LLMPulse.app
	ditto bin/LLMPulse.app $(HOME)/.local/opt/LLMPulse.app
	@echo "✓ LLMPulse installed to $(HOME)/.local/opt/LLMPulse.app"

refresh-llmpulse:
	$(MAKE) -B build-llmpulse
	@pkill -x LLMPulse 2>/dev/null || true
	$(MAKE) install-llmpulse
	@open -n "$(HOME)/.local/opt/LLMPulse.app"

uninstall-llmpulse:
	-pkill -x LLMPulse 2>/dev/null
	rm -rf $(HOME)/.local/opt/LLMPulse.app
	@echo "✓ LLMPulse removed (quota cache and Claude settings untouched)"


.PHONY: enable-llmpulse-login disable-llmpulse-login status-llmpulse-login

enable-llmpulse-login: install-llmpulse
	@/bin/bash tools/llmpulse/login-item.sh enable

disable-llmpulse-login:
	@/bin/bash tools/llmpulse/login-item.sh disable

status-llmpulse-login:
	@/bin/bash tools/llmpulse/login-item.sh status

# PowerPulse phase 0: explicit opt-in hardware probe, not installed by default.
.PHONY: build-powerpulse-probe test-powerpulse-probe probe-powerpulse

bin/powerpulse-probe: tools/powerpulse/powerpulse-probe.swift | bin
	$(SWIFTC) -parse-as-library $(SWIFTFLAGS) -framework IOKit tools/powerpulse/powerpulse-probe.swift -o bin/powerpulse-probe

build-powerpulse-probe: bin/powerpulse-probe

test-powerpulse-probe: build-powerpulse-probe
	./bin/powerpulse-probe --self-test

probe-powerpulse: build-powerpulse-probe
	./bin/powerpulse-probe

# PowerPulse: native menu bar + SQLite history, explicit opt-in.
.PHONY: build-powerpulse install-powerpulse refresh-powerpulse test-powerpulse uninstall-powerpulse
POWERPULSE_SOURCES = tools/powerpulse/powerpulse-probe.swift tools/powerpulse/PowerStore.swift tools/powerpulse/powerpulse.swift
POWERPULSE_TARGET = $(shell uname -m)-apple-macosx13.0

bin/PowerPulse.app/Contents/MacOS/PowerPulse: $(POWERPULSE_SOURCES) tools/powerpulse/Info.plist | bin
	mkdir -p bin/PowerPulse.app/Contents/MacOS
	$(SWIFTC) -parse-as-library $(SWIFTFLAGS) -D POWERPULSE_APP -target $(POWERPULSE_TARGET) -framework AppKit -framework IOKit -lsqlite3 $(POWERPULSE_SOURCES) -o bin/PowerPulse.app/Contents/MacOS/PowerPulse
	cp tools/powerpulse/Info.plist bin/PowerPulse.app/Contents/Info.plist
	codesign --force --sign - bin/PowerPulse.app

build-powerpulse: bin/PowerPulse.app/Contents/MacOS/PowerPulse

test-powerpulse: test-powerpulse-probe build-powerpulse
	/bin/bash -n tools/powerpulse/login-item.sh
	bin/PowerPulse.app/Contents/MacOS/PowerPulse --self-test
	plutil -lint bin/PowerPulse.app/Contents/Info.plist

install-powerpulse: build-powerpulse
	mkdir -p "$(HOME)/.local/opt"
	rm -rf "$(HOME)/.local/opt/PowerPulse.app"
	ditto bin/PowerPulse.app "$(HOME)/.local/opt/PowerPulse.app"

refresh-powerpulse:
	$(MAKE) -B build-powerpulse
	@pkill -x PowerPulse 2>/dev/null || true
	$(MAKE) install-powerpulse
	open "$(HOME)/.local/opt/PowerPulse.app"

uninstall-powerpulse:
	@/bin/bash tools/powerpulse/login-item.sh disable
	@pkill -x PowerPulse 2>/dev/null || true
	rm -rf "$(HOME)/.local/opt/PowerPulse.app"
	@echo "PowerPulse removed; history retained in Library/Application Support/PowerPulse."

.PHONY: enable-powerpulse-login disable-powerpulse-login status-powerpulse-login
enable-powerpulse-login: install-powerpulse
	/bin/bash tools/powerpulse/login-item.sh enable
disable-powerpulse-login:
	/bin/bash tools/powerpulse/login-item.sh disable
status-powerpulse-login:
	/bin/bash tools/powerpulse/login-item.sh status
