SWIFTC ?= swiftc
.PHONY: all test clean
all: ledpulse-smc
ledpulse-smc: ../shared/AppleSMC.swift ledpulse-smc.swift
	cat $^ > .ledpulse-combined.swift
	$(SWIFTC) -O -D LEDPULSE_EXPERIMENT -framework IOKit .ledpulse-combined.swift -o $@
test: ledpulse-smc
	./ledpulse-smc self-test
clean:
	rm -f ledpulse-smc .ledpulse-combined.swift

.PHONY: install-helper uninstall-helper
install-helper: test
	sudo /bin/bash install-helper.sh
uninstall-helper:
	sudo /bin/bash uninstall-helper.sh

.PHONY: upgrade-helper
upgrade-helper: test
	sudo /bin/bash upgrade-helper.sh
