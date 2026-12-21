PREFIX ?= $(HOME)/.local/bin
SWIFTC ?= swiftc
PULSE_MENU_UI = tools/shared/PulseAppearance.swift tools/shared/PulseUI.swift
SWIFTFLAGS = -O

# Never inherit the Swift toolchain's default OS target: it can exceed the host OS.
# Keep portable unit tests runnable on Linux, while all Darwin builds share one target.
HOST_OS := $(shell uname -s)
MACOS_ARCH := $(shell uname -m)
MACOS_MIN_VERSION := 13.0
MACOS_TARGET_FLAGS = $(if $(filter Darwin,$(HOST_OS)),-target $(MACOS_ARCH)-apple-macosx$(MACOS_MIN_VERSION))

.PHONY: all build install clean uninstall install-terminalclip refresh-terminalclip uninstall-terminalclip test-terminalclip build-runnerpulse install-runnerpulse refresh-runnerpulse test-runnerpulse uninstall-runnerpulse install-runnerpulse-observer uninstall-runnerpulse-observer

all: build

bin:
	mkdir -p bin

bin/menumeter-combined.swift: tools/shared/PulseTelemetry.swift tools/shared/PulseGPU.swift $(PULSE_MENU_UI) tools/menumeter/menumeter.swift | bin
	cat $^ > $@

bin/menumeter: bin/menumeter-combined.swift Makefile | bin
	$(SWIFTC) $(MACOS_TARGET_FLAGS) $(SWIFTFLAGS) -framework AppKit -framework IOKit bin/menumeter-combined.swift -o bin/menumeter

.PHONY: build-menumeter test-menumeter refresh-menumeter

build-menumeter: bin/menumeter

test-menumeter: bin/menumeter-combined.swift | bin
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -typecheck -framework AppKit -framework IOKit bin/menumeter-combined.swift
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -D MENUMETER_TEST -framework AppKit -framework IOKit bin/menumeter-combined.swift -o bin/menumeter-tests
	./bin/menumeter-tests

# Rebuild and restart only MenuMeter, without reinstalling unrelated utilities.
refresh-menumeter:
	$(MAKE) -B build-menumeter
	mkdir -p $(PREFIX)
	install -m 755 bin/menumeter $(PREFIX)/menumeter
	cp bin/menumeter-combined.swift $(PREFIX)/menumeter.swift
	@pkill -x menumeter 2>/dev/null || true
	@sleep 1
	@nohup $(PREFIX)/menumeter >/dev/null 2>&1 </dev/null &
	@echo "✓ SystemPulse refreshed"

bin/terminalclip-combined.swift: tools/shared/PulseTelemetry.swift $(PULSE_MENU_UI) tools/terminalclip/terminalclip.swift | bin
	cat $^ > $@

bin/TerminalClip.app/Contents/MacOS/TerminalClip: bin/terminalclip-combined.swift tools/terminalclip/Info.plist Makefile | bin
	mkdir -p bin/TerminalClip.app/Contents/MacOS
	$(SWIFTC) $(MACOS_TARGET_FLAGS) $(SWIFTFLAGS) -framework AppKit -framework ApplicationServices -framework Carbon bin/terminalclip-combined.swift -o bin/TerminalClip.app/Contents/MacOS/TerminalClip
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
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -D TERMINALCLIP_TEST tools/terminalclip/terminalclip.swift tools/terminalclip/tests/main.swift -o bin/terminalclip-tests
	./bin/terminalclip-tests
	@if [ "$$(uname -s)" = Darwin ]; then $(MAKE) bin/terminalclip-combined.swift && $(SWIFTC) $(MACOS_TARGET_FLAGS) -typecheck -framework AppKit -framework ApplicationServices -framework Carbon bin/terminalclip-combined.swift; fi

install: build
	mkdir -p $(PREFIX)
	install -m 755 bin/menumeter $(PREFIX)/menumeter
	cp bin/menumeter-combined.swift $(PREFIX)/menumeter.swift
	@echo "✓ SystemPulse installed to $(PREFIX)/menumeter"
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
bin/RunnerPulse.app/Contents/MacOS/RunnerPulse: tools/shared/PulseTelemetry.swift $(PULSE_MENU_UI) tools/runnerpulse/runnerpulse.swift tools/runnerpulse/Info.plist Makefile | bin
	mkdir -p bin/RunnerPulse.app/Contents/MacOS
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library $(SWIFTFLAGS) -framework AppKit -framework SwiftUI -framework Security tools/shared/PulseTelemetry.swift $(PULSE_MENU_UI) tools/runnerpulse/runnerpulse.swift -o bin/RunnerPulse.app/Contents/MacOS/RunnerPulse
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
	@bash tools/shared/check-swiftui-clt.sh tools/runnerpulse/runnerpulse.swift
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -D RUNNERPULSE_TEST tools/runnerpulse/runnerpulse.swift tools/runnerpulse/tests/main.swift -o bin/runnerpulse-tests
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

bin/DisplayPulse.app/Contents/MacOS/DisplayPulse: tools/shared/PulseTelemetry.swift $(PULSE_MENU_UI) tools/displaypulse/displaypulse.swift tools/displaypulse/Info.plist tools/displaypulse/build-icon.sh tools/displaypulse/assets/DisplayPulse.webp Makefile | bin
	mkdir -p bin/DisplayPulse.app/Contents/MacOS
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library $(SWIFTFLAGS) -framework AppKit tools/shared/PulseTelemetry.swift $(PULSE_MENU_UI) tools/displaypulse/displaypulse.swift -o bin/DisplayPulse.app/Contents/MacOS/DisplayPulse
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
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library -D DISPLAYPULSE_TEST -framework AppKit tools/shared/PulseTelemetry.swift $(PULSE_MENU_UI) tools/displaypulse/displaypulse.swift -o bin/displaypulse-probe-tests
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

bin/PortPulse.app/Contents/MacOS/PortPulse: tools/shared/PulseTelemetry.swift $(PULSE_MENU_UI) tools/portpulse/portpulse.swift tools/portpulse/Info.plist Makefile | bin
	mkdir -p bin/PortPulse.app/Contents/MacOS
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library $(SWIFTFLAGS) -framework AppKit tools/shared/PulseTelemetry.swift $(PULSE_MENU_UI) tools/portpulse/portpulse.swift -o bin/PortPulse.app/Contents/MacOS/PortPulse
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
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library -D PORTPULSE_TEST $(if $(filter Darwin,$(shell uname -s)),$(PULSE_MENU_UI)) tools/shared/PulseTelemetry.swift tools/portpulse/portpulse.swift tools/portpulse/tests/main.swift -o bin/portpulse-tests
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

LLMPULSE_SOURCES = $(PULSE_MENU_UI) tools/shared/PulseTelemetry.swift tools/shared/PulseGPU.swift tools/llmpulse/KorgisProcessCore.swift tools/llmpulse/QuotaCore.swift tools/llmpulse/QuotaPresentation.swift tools/llmpulse/QuotaRuntime.swift tools/llmpulse/ClaudeStatusLineManager.swift tools/llmpulse/llmpulse.swift

# Match LSMinimumSystemVersion in tools/llmpulse/Info.plist; do not rely on
# the SDK/compiler default (e.g. a newer local Xcode can emit a macOS 26 binary).

bin/LLMPulse.app/Contents/MacOS/LLMPulse: $(LLMPULSE_SOURCES) tools/llmpulse/Info.plist Makefile | bin
	mkdir -p bin/LLMPulse.app/Contents/MacOS
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library $(SWIFTFLAGS) -framework AppKit -framework SwiftUI -framework Combine -framework IOKit $(LLMPULSE_SOURCES) -o bin/LLMPulse.app/Contents/MacOS/LLMPulse
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library $(SWIFTFLAGS) tools/llmpulse/QuotaCore.swift tools/llmpulse/QuotaRuntime.swift tools/llmpulse/ingest.swift -o bin/LLMPulse.app/Contents/MacOS/LLMPulseIngest
	cp tools/llmpulse/Info.plist bin/LLMPulse.app/Contents/Info.plist
	codesign --force --sign - bin/LLMPulse.app

build-llmpulse: bin/LLMPulse.app/Contents/MacOS/LLMPulse
	@/bin/bash tools/llmpulse/check-compatibility.sh bin/LLMPulse.app

test-llmpulse: test-pulse-telemetry | bin
	@/bin/bash -n tools/llmpulse/login-item.sh
	@/bin/bash -n tools/llmpulse/check-compatibility.sh
	@/bin/bash -n tools/llmpulse/tests/native-check.sh
	$(SWIFTC) $(MACOS_TARGET_FLAGS) tools/llmpulse/QuotaCore.swift tools/llmpulse/tests/main.swift -o bin/llmpulse-tests
	./bin/llmpulse-tests
	$(SWIFTC) $(MACOS_TARGET_FLAGS) tools/llmpulse/QuotaCore.swift tools/llmpulse/QuotaPresentation.swift tools/llmpulse/tests/presentation/main.swift -o bin/llmpulse-presentation-tests
	./bin/llmpulse-presentation-tests
	$(SWIFTC) $(MACOS_TARGET_FLAGS) tools/llmpulse/ClaudeStatusLineManager.swift tools/llmpulse/tests/claude-connection/main.swift -o bin/llmpulse-claude-connection-tests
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

# PulseHub: standalone desktop launcher, not a menu-bar status item.
.PHONY: build-pulsehub install-pulsehub refresh-pulsehub test-pulsehub
PULSEHUB_SOURCES = $(PULSE_MENU_UI) tools/pulsehub/AppearanceView.swift tools/shared/PulseTelemetry.swift tools/pulsehub/ToolSpec.swift tools/pulsehub/MainSource.swift tools/pulsehub/PulseBrand.swift tools/pulsehub/pulsehub.swift
PULSEHUB_ASSETS = tools/pulsehub/assets/render-brand.swift tools/pulsehub/build-icon.sh

bin/PulseHub.app/Contents/MacOS/PulseHub: $(PULSEHUB_SOURCES) $(PULSEHUB_ASSETS) tools/pulsehub/Info.plist Makefile | bin
	mkdir -p bin/PulseHub.app/Contents/MacOS
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library $(SWIFTFLAGS) -framework AppKit -framework SwiftUI -framework Combine $(PULSEHUB_SOURCES) -o $@
	cp tools/pulsehub/Info.plist bin/PulseHub.app/Contents/Info.plist
	/bin/bash tools/pulsehub/build-icon.sh $(MACOS_TARGET_FLAGS)
	codesign --force --sign - bin/PulseHub.app

build-pulsehub: bin/PulseHub.app/Contents/MacOS/PulseHub

install-pulsehub: build-pulsehub
	mkdir -p "$(HOME)/Applications"
	ditto bin/PulseHub.app "$(HOME)/Applications/PulseHub.app"
	@test -s "$(HOME)/Applications/PulseHub.app/Contents/Resources/PulseHub.icns"
	@test -s "$(HOME)/Applications/PulseHub.app/Contents/Resources/PulseHubMark.png"
	codesign --verify --strict "$(HOME)/Applications/PulseHub.app"
	@register="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"; \
		if [ -x "$$register" ]; then "$$register" -f "$(HOME)/Applications/PulseHub.app" || echo "Warning: LaunchServices registration failed"; fi

refresh-pulsehub:
	$(MAKE) -B build-pulsehub
	@if pgrep -x PulseHub >/dev/null; then echo 'Quit PulseHub before refreshing (an operation may be in progress).'; exit 1; fi
	$(MAKE) install-pulsehub
	open "$(HOME)/Applications/PulseHub.app"

test-pulsehub: | bin
	@bash tools/shared/check-swiftui-clt.sh tools/pulsehub/*.swift
	$(SWIFTC) $(MACOS_TARGET_FLAGS) tools/pulsehub/ToolSpec.swift tools/pulsehub/MainSource.swift tools/pulsehub/tests/main.swift -o bin/pulsehub-tests
	./bin/pulsehub-tests
	@if [ "$$(uname -s)" = Darwin ]; then $(MAKE) build-pulsehub && plutil -lint bin/PulseHub.app/Contents/Info.plist && codesign --verify --strict bin/PulseHub.app && test "$$(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' bin/PulseHub.app/Contents/Info.plist)" = false; fi
	@/bin/bash -n tools/pulsehub/build-icon.sh
	@if [ "$$(uname -s)" = Darwin ]; then test -s bin/PulseHub.app/Contents/Resources/PulseHub.icns && test -s bin/PulseHub.app/Contents/Resources/PulseHubMark.png && test "$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' bin/PulseHub.app/Contents/Info.plist)" = PulseHub.icns; fi

# LinkedInPulse: AppKit + persistent WebKit, no external dependencies.
.PHONY: build-linkedinpulse test-linkedinpulse install-linkedinpulse refresh-linkedinpulse uninstall-linkedinpulse

LINKEDINPULSE_APP = bin/LinkedInPulse.app
LINKEDINPULSE_INSTALL = $(HOME)/.local/opt/LinkedInPulse.app

$(LINKEDINPULSE_APP)/Contents/MacOS/LinkedInPulse: tools/shared/PulseTelemetry.swift $(PULSE_MENU_UI) tools/linkedinpulse/linkedinpulse.swift tools/linkedinpulse/Info.plist Makefile | bin
	mkdir -p "$(LINKEDINPULSE_APP)/Contents/MacOS"
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library $(SWIFTFLAGS) -framework AppKit -framework WebKit tools/shared/PulseTelemetry.swift $(PULSE_MENU_UI) tools/linkedinpulse/linkedinpulse.swift -o "$@"
	cp tools/linkedinpulse/Info.plist "$(LINKEDINPULSE_APP)/Contents/Info.plist"
	codesign --force --sign - "$(LINKEDINPULSE_APP)"

build-linkedinpulse: $(LINKEDINPULSE_APP)/Contents/MacOS/LinkedInPulse

test-linkedinpulse: | bin
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library -D LINKEDINPULSE_TEST tools/linkedinpulse/linkedinpulse.swift -o bin/linkedinpulse-tests
	./bin/linkedinpulse-tests
	@if [ "$$(uname -s)" = Darwin ]; then \
		$(MAKE) build-linkedinpulse && \
		plutil -lint "$(LINKEDINPULSE_APP)/Contents/Info.plist" && \
		test "$$(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' "$(LINKEDINPULSE_APP)/Contents/Info.plist")" = true && \
		codesign --verify "$(LINKEDINPULSE_APP)"; \
	fi

install-linkedinpulse: build-linkedinpulse
	mkdir -p "$(HOME)/.local/opt"
	rm -rf "$(LINKEDINPULSE_INSTALL)"
	ditto "$(LINKEDINPULSE_APP)" "$(LINKEDINPULSE_INSTALL)"
	@echo "✓ LinkedInPulse installed to $(LINKEDINPULSE_INSTALL)"

refresh-linkedinpulse:
	$(MAKE) -B build-linkedinpulse
	@pkill -x LinkedInPulse 2>/dev/null || true
	$(MAKE) install-linkedinpulse
	@open -n "$(LINKEDINPULSE_INSTALL)"

uninstall-linkedinpulse:
	-pkill -x LinkedInPulse 2>/dev/null
	rm -rf "$(LINKEDINPULSE_INSTALL)"
	@echo "✓ LinkedInPulse removed (WebKit session data retained)"

build: build-linkedinpulse
install: install-linkedinpulse
uninstall: uninstall-linkedinpulse

# WhatsPulse: experimental opt-in native WhatsApp Web wrapper.
.PHONY: build-whatspulse install-whatspulse refresh-whatspulse test-whatspulse uninstall-whatspulse
bin/WhatsPulse.app/Contents/MacOS/WhatsPulse: tools/shared/PulseTelemetry.swift $(PULSE_MENU_UI) tools/whatspulse/whatspulse.swift tools/whatspulse/Info.plist Makefile | bin
	mkdir -p bin/WhatsPulse.app/Contents/MacOS
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library $(SWIFTFLAGS) -framework AppKit -framework WebKit -framework UserNotifications tools/shared/PulseTelemetry.swift $(PULSE_MENU_UI) tools/whatspulse/whatspulse.swift -o bin/WhatsPulse.app/Contents/MacOS/WhatsPulse
	cp tools/whatspulse/Info.plist bin/WhatsPulse.app/Contents/Info.plist
	codesign --force --sign - bin/WhatsPulse.app

build-whatspulse: bin/WhatsPulse.app/Contents/MacOS/WhatsPulse

test-whatspulse: build-whatspulse
	plutil -lint bin/WhatsPulse.app/Contents/Info.plist
	@test "$$(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' bin/WhatsPulse.app/Contents/Info.plist)" = "true"
	bin/WhatsPulse.app/Contents/MacOS/WhatsPulse --self-test
	@/bin/bash -n tools/whatspulse/login-item.sh
	@/bin/bash -n tools/whatspulse/start.sh
	@/bin/bash tools/whatspulse/login-item.sh self-test

install-whatspulse: build-whatspulse
	mkdir -p "$(HOME)/.local/opt"
	@/usr/bin/pkill -u "$$(/usr/bin/id -u)" -x WhatsPulse 2>/dev/null || true
	@for attempt in 1 2 3 4 5 6 7 8 9 10; do \
		if ! /usr/bin/pgrep -u "$$(/usr/bin/id -u)" -x WhatsPulse >/dev/null 2>&1; then break; fi; \
		sleep 1; \
	done; \
	if /usr/bin/pgrep -u "$$(/usr/bin/id -u)" -x WhatsPulse >/dev/null 2>&1; then \
		echo "WhatsPulse is still exiting; installation aborted." >&2; exit 1; \
	fi
	rm -rf "$(HOME)/.local/opt/WhatsPulse.app"
	ditto bin/WhatsPulse.app "$(HOME)/.local/opt/WhatsPulse.app"

refresh-whatspulse:
	$(MAKE) -B build-whatspulse
	$(MAKE) install-whatspulse
	@/bin/bash tools/whatspulse/start.sh "$(HOME)/.local/opt/WhatsPulse.app"

uninstall-whatspulse:
	@/bin/bash tools/whatspulse/login-item.sh disable
	@pkill -x WhatsPulse 2>/dev/null || true
	rm -rf "$(HOME)/.local/opt/WhatsPulse.app"
	@echo "WhatsPulse removed; WebKit session data retained. Revoke linked device in WhatsApp if needed."

.PHONY: enable-whatspulse-login disable-whatspulse-login status-whatspulse-login
enable-whatspulse-login: install-whatspulse
	@/bin/bash tools/whatspulse/login-item.sh enable

disable-whatspulse-login:
	@/bin/bash tools/whatspulse/login-item.sh disable

status-whatspulse-login:
	@/bin/bash tools/whatspulse/login-item.sh status


# ThermalPulse is independently installable via the standard PulseHub contract.
.PHONY: build-thermalpulse test-thermalpulse install-thermalpulse refresh-thermalpulse uninstall-thermalpulse enable-thermalpulse-login disable-thermalpulse-login status-thermalpulse-login
THERMALPULSE_SOURCES = tools/shared/PulseTelemetry.swift tools/shared/AppleSMC.swift $(PULSE_MENU_UI) tools/shared/PulsePanel.swift tools/shared/ThermalCore.swift tools/thermalpulse/thermalpulse.swift

bin/thermalpulse-combined.swift: $(THERMALPULSE_SOURCES) | bin
	cat $^ > $@

bin/ThermalPulse.app/Contents/MacOS/ThermalPulse: bin/thermalpulse-combined.swift tools/thermalpulse/Info.plist Makefile
	mkdir -p bin/ThermalPulse.app/Contents/MacOS
	$(SWIFTC) $(MACOS_TARGET_FLAGS) $(SWIFTFLAGS) -framework AppKit -framework IOKit $< -o $@
	cp tools/thermalpulse/Info.plist bin/ThermalPulse.app/Contents/Info.plist
	codesign --force --sign - bin/ThermalPulse.app

build-thermalpulse: bin/ThermalPulse.app/Contents/MacOS/ThermalPulse

test-thermalpulse: build-thermalpulse
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -D THERMALPULSE_TEST -framework AppKit -framework IOKit bin/thermalpulse-combined.swift -o bin/thermalpulse-tests
	./bin/thermalpulse-tests
	plutil -lint bin/ThermalPulse.app/Contents/Info.plist
	bash -n tools/thermalpulse/login-item.sh

install-thermalpulse: build-thermalpulse
	mkdir -p "$(HOME)/.local/opt"
	rm -rf "$(HOME)/.local/opt/ThermalPulse.app"
	ditto bin/ThermalPulse.app "$(HOME)/.local/opt/ThermalPulse.app"

refresh-thermalpulse:
	$(MAKE) -B build-thermalpulse
	@pkill -x ThermalPulse 2>/dev/null || true
	$(MAKE) install-thermalpulse
	open -n "$(HOME)/.local/opt/ThermalPulse.app"

enable-thermalpulse-login: install-thermalpulse
	bash tools/thermalpulse/login-item.sh enable

disable-thermalpulse-login:
	bash tools/thermalpulse/login-item.sh disable

status-thermalpulse-login:
	bash tools/thermalpulse/login-item.sh status

uninstall-thermalpulse: disable-thermalpulse-login
	@pkill -x ThermalPulse 2>/dev/null || true
	rm -rf "$(HOME)/.local/opt/ThermalPulse.app"

# PowerPulse is independently installable via the standard PulseHub contract.
.PHONY: build-powerpulse test-powerpulse install-powerpulse refresh-powerpulse uninstall-powerpulse enable-powerpulse-login disable-powerpulse-login status-powerpulse-login
POWERPULSE_SOURCES = tools/shared/PulseTelemetry.swift tools/shared/AppleSMC.swift $(PULSE_MENU_UI) tools/shared/PulsePanel.swift tools/shared/ThermalCore.swift tools/powerpulse/PowerCore.swift tools/powerpulse/powerpulse.swift

bin/powerpulse-combined.swift: $(POWERPULSE_SOURCES) | bin
	cat $^ > $@

bin/PowerPulse.app/Contents/MacOS/PowerPulse: bin/powerpulse-combined.swift tools/powerpulse/Info.plist Makefile
	mkdir -p bin/PowerPulse.app/Contents/MacOS
	$(SWIFTC) $(MACOS_TARGET_FLAGS) $(SWIFTFLAGS) -framework AppKit -framework IOKit $< -o $@
	cp tools/powerpulse/Info.plist bin/PowerPulse.app/Contents/Info.plist
	codesign --force --sign - bin/PowerPulse.app

build-powerpulse: bin/PowerPulse.app/Contents/MacOS/PowerPulse

test-powerpulse: build-powerpulse
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -D POWERPULSE_TEST -framework AppKit -framework IOKit bin/powerpulse-combined.swift -o bin/powerpulse-tests
	./bin/powerpulse-tests
	plutil -lint bin/PowerPulse.app/Contents/Info.plist
	bash -n tools/powerpulse/login-item.sh

install-powerpulse: build-powerpulse
	mkdir -p "$(HOME)/.local/opt"
	rm -rf "$(HOME)/.local/opt/PowerPulse.app"
	ditto bin/PowerPulse.app "$(HOME)/.local/opt/PowerPulse.app"

refresh-powerpulse:
	$(MAKE) -B build-powerpulse
	@pkill -x PowerPulse 2>/dev/null || true
	$(MAKE) install-powerpulse
	open -n "$(HOME)/.local/opt/PowerPulse.app"

enable-powerpulse-login: install-powerpulse
	bash tools/powerpulse/login-item.sh enable

disable-powerpulse-login:
	bash tools/powerpulse/login-item.sh disable

status-powerpulse-login:
	bash tools/powerpulse/login-item.sh status

uninstall-powerpulse: disable-powerpulse-login
	@pkill -x PowerPulse 2>/dev/null || true
	rm -rf "$(HOME)/.local/opt/PowerPulse.app"

.PHONY: test-pulse-telemetry
test-pulse-telemetry: | bin
	$(SWIFTC) $(MACOS_TARGET_FLAGS) tools/shared/PulseTelemetry.swift tools/llmpulse/KorgisProcessCore.swift tools/shared/tests/telemetry/main.swift -o bin/pulse-telemetry-tests
	./bin/pulse-telemetry-tests

.PHONY: test-macos-target
test-macos-target:
	@set -e; for arch in arm64 x86_64; do \
		plan="$$( $(MAKE) -n -B HOST_OS=Darwin MACOS_ARCH=$$arch SWIFTC=__pulse_swiftc__ build-menumeter bin/TerminalClip.app/Contents/MacOS/TerminalClip build-runnerpulse build-displaypulse build-portpulse build-llmpulse build-pulsehub build-linkedinpulse build-whatspulse build-thermalpulse build-powerpulse build-networkpulse build-tunnelpulse build-diskpulse )"; \
		printf '%s\n' "$$plan" | awk -v expected="$$arch-apple-macosx$(MACOS_MIN_VERSION)" '$$1 == "__pulse_swiftc__" { n++; targets=0; for(i=2;i<=NF;i++) if($$i=="-target") { targets++; if($$(i+1)!=expected) bad=1 } if(targets!=1) bad=1 } END { if(n!=16 || bad) { print "Deployment target contract failed: " expected ", compiler invocations=" n > "/dev/stderr"; exit 1 } }'; \
	done
	@echo "Shared macOS deployment target verified for 16 executables on arm64 and x86_64"

.PHONY: test-menubar-contract
test-menubar-contract: test-macos-target
	bash tools/shared/check-menubar-contract.sh

.PHONY: test-menubar-layout
test-menubar-layout: | bin
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library -framework AppKit $(PULSE_MENU_UI) tools/shared/tests/menubar/LayoutTests.swift -o bin/menubar-layout-tests
	./bin/menubar-layout-tests


.PHONY: test-pulse-appearance
test-pulse-appearance: | bin
	$(SWIFTC) $(MACOS_TARGET_FLAGS) tools/shared/PulseAppearance.swift tools/shared/tests/appearance/main.swift -o bin/pulse-appearance-tests
	./bin/pulse-appearance-tests

# NetworkPulse: passive per-user network monitoring, no elevated helper.
.PHONY: build-networkpulse test-networkpulse install-networkpulse refresh-networkpulse uninstall-networkpulse enable-networkpulse-login disable-networkpulse-login status-networkpulse-login
NETWORKPULSE_CORE = tools/networkpulse/NetworkCore.swift tools/networkpulse/NetworkCollectors.swift
NETWORKPULSE_HISTORY = tools/networkpulse/NetworkHistory.swift
NETWORKPULSE_SQLITE_FLAGS = $(if $(filter Linux,$(HOST_OS)),-I tools/networkpulse/tests/history/SQLite3) -lsqlite3
NETWORKPULSE_POLICY = tools/networkpulse/TrafficPolicy.swift
NETWORKPULSE_SOURCES = $(PULSE_MENU_UI) tools/shared/PulsePanel.swift $(NETWORKPULSE_CORE) $(NETWORKPULSE_HISTORY) $(NETWORKPULSE_POLICY) tools/networkpulse/TrafficControl.swift tools/networkpulse/networkpulse.swift
NETWORKPULSE_APP = bin/NetworkPulse.app
NETWORKPULSE_INSTALL = $(HOME)/.local/opt/NetworkPulse.app

bin/NetworkPulse.app/Contents/MacOS/NetworkPulse: $(NETWORKPULSE_SOURCES) tools/networkpulse/Info.plist Makefile | bin
	mkdir -p "$(NETWORKPULSE_APP)/Contents/MacOS"
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library $(SWIFTFLAGS) -framework AppKit -framework SwiftUI -framework Combine -framework NetworkExtension -framework SystemExtensions -lsqlite3 $(NETWORKPULSE_SOURCES) -o $@
	cp tools/networkpulse/Info.plist "$(NETWORKPULSE_APP)/Contents/Info.plist"
	codesign --force --sign - "$(NETWORKPULSE_APP)"

build-networkpulse: bin/NetworkPulse.app/Contents/MacOS/NetworkPulse

test-networkpulse: test-networkpulse-traffic | bin
	bash tools/shared/check-swiftui-clt.sh tools/networkpulse/networkpulse.swift
	$(SWIFTC) $(MACOS_TARGET_FLAGS) $(NETWORKPULSE_CORE) tools/networkpulse/tests/core/main.swift -o bin/networkpulse-core-tests
	./bin/networkpulse-core-tests
	$(SWIFTC) $(MACOS_TARGET_FLAGS) $(NETWORKPULSE_SQLITE_FLAGS) $(NETWORKPULSE_HISTORY) tools/networkpulse/tests/history/main.swift -o bin/networkpulse-history-tests
	./bin/networkpulse-history-tests
	bash -n tools/networkpulse/login-item.sh
	@if [ "$(HOST_OS)" = Darwin ]; then $(MAKE) build-networkpulse && plutil -lint "$(NETWORKPULSE_APP)/Contents/Info.plist" && codesign --verify --strict "$(NETWORKPULSE_APP)" && "$(NETWORKPULSE_APP)/Contents/MacOS/NetworkPulse" --smoke; fi

install-networkpulse: build-networkpulse
	mkdir -p "$(HOME)/.local/opt"
	ditto "$(NETWORKPULSE_APP)" "$(NETWORKPULSE_INSTALL)"

refresh-networkpulse:
	$(MAKE) -B build-networkpulse
	@pkill -x NetworkPulse 2>/dev/null || true
	$(MAKE) install-networkpulse
	@open -n "$(NETWORKPULSE_INSTALL)"

enable-networkpulse-login: install-networkpulse
	bash tools/networkpulse/login-item.sh enable

disable-networkpulse-login:
	bash tools/networkpulse/login-item.sh disable

status-networkpulse-login:
	bash tools/networkpulse/login-item.sh status

uninstall-networkpulse: disable-networkpulse-login
	-pkill -x NetworkPulse 2>/dev/null
	rm -rf "$(NETWORKPULSE_INSTALL)"
	@echo "NetworkPulse removed (local history retained)"

# TunnelPulse: official tunnel-client supervisor, managed by PulseHub.
.PHONY: build-tunnelpulse test-tunnelpulse install-tunnelpulse refresh-tunnelpulse uninstall-tunnelpulse enable-tunnelpulse-login disable-tunnelpulse-login status-tunnelpulse-login
TUNNELPULSE_APP = bin/TunnelPulse.app
TUNNELPULSE_INSTALL = $(HOME)/.local/opt/TunnelPulse.app
TUNNELPULSE_CORE = tools/tunnelpulse/TunnelHealth.swift tools/tunnelpulse/TunnelConfig.swift

$(TUNNELPULSE_APP)/Contents/Helpers/TunnelPulseGuard: tools/tunnelpulse/TunnelWorker.swift tools/tunnelpulse/TunnelConfig.swift Makefile | bin
	mkdir -p "$(TUNNELPULSE_APP)/Contents/Helpers"
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library $(SWIFTFLAGS) -framework Security tools/tunnelpulse/TunnelConfig.swift tools/tunnelpulse/TunnelWorker.swift -o "$@"
	codesign --force --sign - "$@"

$(TUNNELPULSE_APP)/Contents/MacOS/TunnelPulse: $(PULSE_MENU_UI) tools/shared/PulsePanel.swift $(TUNNELPULSE_CORE) tools/tunnelpulse/tunnelpulse.swift tools/tunnelpulse/Info.plist $(TUNNELPULSE_APP)/Contents/Helpers/TunnelPulseGuard Makefile
	mkdir -p "$(TUNNELPULSE_APP)/Contents/MacOS"
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library $(SWIFTFLAGS) -framework AppKit -framework Security $(PULSE_MENU_UI) tools/shared/PulsePanel.swift $(TUNNELPULSE_CORE) tools/tunnelpulse/tunnelpulse.swift -o "$@"
	cp tools/tunnelpulse/Info.plist "$(TUNNELPULSE_APP)/Contents/Info.plist"
	codesign --force --sign - "$(TUNNELPULSE_APP)"

build-tunnelpulse: $(TUNNELPULSE_APP)/Contents/MacOS/TunnelPulse

test-tunnelpulse: build-tunnelpulse
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -framework Security $(TUNNELPULSE_CORE) tools/tunnelpulse/tests/main.swift -o bin/tunnelpulse-tests
	./bin/tunnelpulse-tests
	python3 tools/tunnelpulse/tests/test_worker.py "$(TUNNELPULSE_APP)/Contents/Helpers/TunnelPulseGuard"
	plutil -lint "$(TUNNELPULSE_APP)/Contents/Info.plist"
	codesign --verify --strict --deep "$(TUNNELPULSE_APP)"
	bash -n tools/tunnelpulse/login-item.sh
	@tmp="$$(mktemp)"; trap 'rm -f "$$tmp"' EXIT; bash tools/tunnelpulse/login-item.sh render "$$tmp"; test "$$(/usr/libexec/PlistBuddy -c 'Print :Label' "$$tmp")" = com.daniele.tunnelpulse; test "$$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:3' "$$tmp")" = "$(TUNNELPULSE_INSTALL)"

install-tunnelpulse: build-tunnelpulse
	@/usr/bin/pkill -u "$$(id -u)" -x TunnelPulse 2>/dev/null || true
	@for attempt in 1 2 3 4 5 6 7 8 9 10; do \
		if ! /usr/bin/pgrep -u "$$(id -u)" -x TunnelPulse >/dev/null 2>&1; then break; fi; sleep 1; done
	@if /usr/bin/pgrep -u "$$(id -u)" -x TunnelPulse >/dev/null 2>&1; then echo "TunnelPulse still running; installation aborted." >&2; exit 1; fi
	mkdir -p "$(HOME)/.local/opt"
	rm -rf "$(TUNNELPULSE_INSTALL)"
	ditto "$(TUNNELPULSE_APP)" "$(TUNNELPULSE_INSTALL)"
	@echo "✓ TunnelPulse installed (starts disconnected)"

refresh-tunnelpulse:
	$(MAKE) -B build-tunnelpulse
	$(MAKE) install-tunnelpulse
	open -n "$(TUNNELPULSE_INSTALL)"

enable-tunnelpulse-login: install-tunnelpulse
	bash tools/tunnelpulse/login-item.sh enable

disable-tunnelpulse-login:
	bash tools/tunnelpulse/login-item.sh disable

status-tunnelpulse-login:
	bash tools/tunnelpulse/login-item.sh status

uninstall-tunnelpulse: disable-tunnelpulse-login
	@/usr/bin/pkill -u "$$(id -u)" -x TunnelPulse 2>/dev/null || true
	rm -rf "$(TUNNELPULSE_INSTALL)"
	@echo "✓ TunnelPulse removed (Keychain and official profile retained)"

# DiskPulse: on-demand desktop utility with passive menu shortcut; installing never starts a service.
.PHONY: build-diskpulse install-diskpulse refresh-diskpulse uninstall-diskpulse test-diskpulse
DISKPULSE_SOURCES = $(PULSE_MENU_UI) tools/diskpulse/DiskCore.swift tools/diskpulse/DiskPulse.swift tools/pulsehub/PulseBrand.swift
DISKPULSE_APP = bin/DiskPulse.app
DISKPULSE_INSTALL = $(HOME)/.local/opt/DiskPulse.app

bin/DiskPulse.app/Contents/MacOS/DiskPulse: $(DISKPULSE_SOURCES) tools/diskpulse/Info.plist Makefile | bin
	mkdir -p "$(DISKPULSE_APP)/Contents/MacOS"
	$(SWIFTC) $(MACOS_TARGET_FLAGS) -parse-as-library $(SWIFTFLAGS) -framework AppKit -framework SwiftUI -framework Combine $(DISKPULSE_SOURCES) -o $@
	cp tools/diskpulse/Info.plist "$(DISKPULSE_APP)/Contents/Info.plist"
	codesign --force --sign - "$(DISKPULSE_APP)"

build-diskpulse: bin/DiskPulse.app/Contents/MacOS/DiskPulse

test-diskpulse: | bin
	bash tools/shared/check-swiftui-clt.sh tools/diskpulse/DiskPulse.swift
	$(SWIFTC) $(MACOS_TARGET_FLAGS) tools/diskpulse/DiskCore.swift tools/diskpulse/tests/main.swift -o bin/diskpulse-tests
	./bin/diskpulse-tests
	@if [ "$(HOST_OS)" = Darwin ]; then $(MAKE) build-diskpulse && plutil -lint "$(DISKPULSE_APP)/Contents/Info.plist" && codesign --verify --strict "$(DISKPULSE_APP)"; fi

install-diskpulse: build-diskpulse
	mkdir -p "$(HOME)/.local/opt"
	ditto "$(DISKPULSE_APP)" "$(DISKPULSE_INSTALL)"

refresh-diskpulse:
	@if pgrep -x DiskPulse >/dev/null; then echo 'Quit DiskPulse before refreshing.'; exit 1; fi
	$(MAKE) -B install-diskpulse

uninstall-diskpulse:
	@if pgrep -x DiskPulse >/dev/null; then echo 'Quit DiskPulse before uninstalling.'; exit 1; fi
	rm -rf "$(DISKPULSE_INSTALL)"
	@echo "DiskPulse removed (saved scan retained)"


# Optional traffic-control edition; no entitlement or system extension is
# added to the standard ad-hoc PulseHub build. Signing is explicit.
.PHONY: build-networkpulse-traffic test-networkpulse-traffic
bin/networkpulse-traffic-provider: $(NETWORKPULSE_POLICY) tools/networkpulse/traffic/TrafficProvider.swift tools/networkpulse/traffic/main.swift Makefile | bin
	$(SWIFTC) $(MACOS_TARGET_FLAGS) $(SWIFTFLAGS) -module-name TrafficProvider -framework Network -framework NetworkExtension $(filter %.swift,$^) -o $@

build-networkpulse-traffic: build-networkpulse bin/networkpulse-traffic-provider
	bash tools/networkpulse/traffic/build-signed.sh

test-networkpulse-traffic: | bin
	$(SWIFTC) $(MACOS_TARGET_FLAGS) $(NETWORKPULSE_POLICY) tools/networkpulse/tests/traffic/main.swift -o bin/networkpulse-traffic-tests
	./bin/networkpulse-traffic-tests
	bash -n tools/networkpulse/traffic/build-signed.sh
	@if [ "$(HOST_OS)" = Darwin ]; then $(MAKE) bin/networkpulse-traffic-provider && plutil -lint tools/networkpulse/traffic/Info.plist tools/networkpulse/traffic/host.entitlements tools/networkpulse/traffic/provider.entitlements; fi
