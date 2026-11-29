# Murmur — build entry points.
#
# Everything here is CLI-only: no Xcode required, no project file to keep in sync.
# `make run` is the one command a new contributor needs.

APP      := Murmur
BUNDLE   := build/$(APP).app
CONFIG   ?= release

.DEFAULT_GOAL := help

.PHONY: help
help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

.PHONY: build
build: ## Compile the executable
	@Scripts/build.sh $(CONFIG)

.PHONY: test
test: ## Run the unit tests (pure logic; no permissions needed)
	@Scripts/run-tests.sh

.PHONY: icon
icon: ## Generate the app icon (.icns)
	@Scripts/make-icon.sh

.PHONY: bundle
bundle: icon ## Build and ad-hoc sign Murmur.app
	@Scripts/bundle.sh $(CONFIG)

.PHONY: run
run: bundle ## Build the app bundle and launch it
	@pkill -x $(APP) 2>/dev/null || true
	@open $(BUNDLE)
	@echo "Launched. Look for the mic icon in the menu bar."

.PHONY: stop
stop: ## Quit a running Murmur
	@pkill -x $(APP) 2>/dev/null || true

.PHONY: install
install: bundle ## Copy Murmur.app into /Applications
	@pkill -x $(APP) 2>/dev/null || true
	rm -rf /Applications/$(APP).app
	cp -R $(BUNDLE) /Applications/
	@echo "Installed to /Applications/$(APP).app"

.PHONY: zip
zip: bundle ## Package the app for distribution
	@cd build && rm -f $(APP).zip && ditto -c -k --sequesterRsrc --keepParent $(APP).app $(APP).zip
	@echo "Wrote build/$(APP).zip"

.PHONY: release
release: ## Developer ID sign, notarize and staple a universal DMG, then its appcast (needs MURMUR_SIGN_IDENTITY)
	@Scripts/release-mac.sh

.PHONY: appcast
appcast: ## Re-sign a DMG for Sparkle and rewrite its appcast (DMG=path/to/Murmur-x.y.z-universal.dmg)
	@test -n "$(DMG)" || { echo "usage: make appcast DMG=build/release/Murmur-x.y.z-universal.dmg"; exit 2; }
	@Scripts/make-appcast.sh "$(DMG)"

.PHONY: logs
logs: ## Stream Murmur's live logs
	log stream --predicate 'subsystem == "com.aariznanji.murmur"' --level debug --style compact

.PHONY: reset-permissions
reset-permissions: ## Revoke all TCC grants (to re-test onboarding)
	tccutil reset Microphone com.aariznanji.murmur || true
	tccutil reset Accessibility com.aariznanji.murmur || true
	tccutil reset ListenEvent com.aariznanji.murmur || true
	@echo "Permissions reset. Relaunch Murmur to walk onboarding again."

.PHONY: clean
clean: ## Remove build products
	rm -rf .build build
