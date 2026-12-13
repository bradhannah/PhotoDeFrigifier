SHELL := /bin/bash

# The app you run is built with optimisations: every key press is noticeably quicker than in a debug build.
# Use CONFIGURATION=debug when you want a faster compile or a debugger-friendly build.
CONFIGURATION ?= release
SWIFT_BIN_PATH = $(shell swift build -c $(CONFIGURATION) --show-bin-path)
APP_BUILD_DIR := .build/apps
MAIN_APP := $(APP_BUILD_DIR)/PhotoDeFrigifier.app
SKILLS := $(notdir $(wildcard skills/*))
# Sign with an Apple Development identity if you have one, so macOS remembers the Photos permission between builds.
# Ad-hoc signing ("-") works, but macOS may ask for Photos access again after each rebuild.
SIGN_IDENTITY ?= -
INSTALL_DIR ?= /Applications
# The README pictures (make screenshots): drawn into SHOTS_DIR, then the three the README uses go to docs/.
SHOTS_DIR := .build/screenshots
APPEARANCE ?= dark

.DEFAULT_GOAL := help

.PHONY: help doctor build build-release test format format-check plist-check check package validate-bundle run \
	install screenshots screenshots-ready install-skills uninstall-skills open-project clean

help: ## Show common project operations.
	@printf "PhotoDeFrigifier\n\n"
	@printf "  make run               Build, package and open the app\n"
	@printf "  make install           Build, package and copy the app into /Applications\n"
	@printf "  make test              Run unit tests\n"
	@printf "  make check             Plist, tests and build\n"
	@printf "  make package           Assemble and sign .build/apps/PhotoDeFrigifier.app\n"
	@printf "  make format            Apply swift-format (make format-check only reports)\n"
	@printf "  make screenshots       Redraw the README pictures (needs ALBUM=... and PHOTO=...)\n"
	@printf "  make install-skills    Link skills/* into ~/.claude/skills so every Claude session can use them\n"
	@printf "  make uninstall-skills  Remove those links\n"
	@printf "  make clean             Remove build output\n"

doctor: ## Verify the local development toolchain.
	@command -v xcodebuild >/dev/null || { printf "Missing xcodebuild\n"; exit 1; }
	@command -v swift >/dev/null || { printf "Missing swift\n"; exit 1; }
	@command -v codesign >/dev/null || { printf "Missing codesign\n"; exit 1; }
	@xcodebuild -version
	@swift --version

build: ## Build all products using CONFIGURATION (default: release).
	swift build -c $(CONFIGURATION)

build-release: ## Build with release optimizations.
	swift build -c release

test: ## Run unit tests.
	swift test

format: ## Apply swift-format to source and test code.
	xcrun swift-format format --in-place --recursive Sources Tests Package.swift

format-check: ## Fail if Swift code is not formatted.
	xcrun swift-format lint --strict --recursive Sources Tests Package.swift

plist-check: ## Validate the app property list.
	plutil -lint Config/PhotoDeFrigifier-Info.plist

check: plist-check test build ## Run the standard local quality gate.

package: build plist-check ## Assemble and sign PhotoDeFrigifier.app.
	@if [ "$(SIGN_IDENTITY)" != "-" ] && ! security find-identity -v -p codesigning | grep -qF "$(SIGN_IDENTITY)"; then \
		printf "No signing certificate matching \"%s\" in your keychain.\n" "$(SIGN_IDENTITY)"; \
		printf "Create one in Xcode › Settings › Accounts › (your Apple ID) › Manage Certificates › + › Apple Development,\n"; \
		printf "or build without SIGN_IDENTITY (ad-hoc signing). The existing app was left as it was.\n"; \
		exit 1; \
	fi
	rm -rf "$(MAIN_APP)"
	mkdir -p "$(MAIN_APP)/Contents/MacOS" "$(MAIN_APP)/Contents/Resources"
	cp "$(SWIFT_BIN_PATH)/PhotoDeFrigifierApp" "$(MAIN_APP)/Contents/MacOS/PhotoDeFrigifierApp"
	cp "Config/PhotoDeFrigifier-Info.plist" "$(MAIN_APP)/Contents/Info.plist"
	codesign --force --sign "$(SIGN_IDENTITY)" "$(MAIN_APP)"

validate-bundle: package ## Verify the assembled app signature and property list.
	plutil -lint "$(MAIN_APP)/Contents/Info.plist"
	codesign --verify --deep --strict "$(MAIN_APP)"

run: package ## Assemble and launch the app.
	open "$(MAIN_APP)"

install: package ## Copy the app into INSTALL_DIR (default: /Applications), replacing an earlier copy.
	@if pgrep -xq PhotoDeFrigifierApp; then \
		printf "PhotoDeFrigifier is running. Quit it, then run make install again.\n"; \
		exit 1; \
	fi
	rm -rf "$(INSTALL_DIR)/PhotoDeFrigifier.app"
	ditto "$(MAIN_APP)" "$(INSTALL_DIR)/PhotoDeFrigifier.app"
	@printf "Installed %s\n" "$(INSTALL_DIR)/PhotoDeFrigifier.app"

# The app draws its own pictures (read-only: nothing changes in Photos or the review store). The review screen
# shows one photo of yours, so you say which: ALBUM is an album's title, PHOTO a file name in it or its number.
screenshots: screenshots-ready package ## Redraw the README pictures: make screenshots ALBUM="<album title>" PHOTO=<file name>
	rm -rf "$(SHOTS_DIR)"
	open -W "$(MAIN_APP)" --args --snapshot "$(CURDIR)/$(SHOTS_DIR)" --album "$(ALBUM)" --photo "$(PHOTO)" --appearance "$(APPEARANCE)"
	@if [ ! -f "$(SHOTS_DIR)/progress.png" ]; then \
		cat "$(SHOTS_DIR)/snapshot-problem.txt" 2>/dev/null; \
		printf "The pictures weren't drawn.\n"; \
		exit 1; \
	fi
	mkdir -p docs
	sips -s format jpeg -s formatOptions 88 "$(SHOTS_DIR)/review.png" --out docs/review.jpg >/dev/null
	cp "$(SHOTS_DIR)/summary.png" "$(SHOTS_DIR)/progress.png" docs/
	@printf "Redrew docs/review.jpg, docs/summary.png and docs/progress.png.\n"
	@printf "Look at them before you commit: the first shows a photo of yours, and all three show your own numbers.\n"

# Checked before anything is built: packaging replaces the app, which mustn't happen under a running copy.
screenshots-ready:
	@if [ -z "$(ALBUM)" ] || [ -z "$(PHOTO)" ]; then \
		printf "Say which photo the review screen should show:\n"; \
		printf "  make screenshots ALBUM=\"<album title>\" PHOTO=<file name, or its number in the album>\n"; \
		printf "To choose one, draw the album as numbered pictures first:\n"; \
		printf "  open %s --args --snapshot <folder> --album \"<album title>\" --contact-sheet yes\n" "$(MAIN_APP)"; \
		exit 1; \
	fi
	@if pgrep -xq PhotoDeFrigifierApp; then \
		printf "PhotoDeFrigifier is running. Quit it, then run make screenshots again.\n"; \
		exit 1; \
	fi

install-skills: ## Symlink each skill folder into ~/.claude/skills.
	@mkdir -p "$(HOME)/.claude/skills"
	@for s in $(SKILLS); do \
		dest="$(HOME)/.claude/skills/$$s"; \
		if [ -e "$$dest" ] && [ ! -L "$$dest" ]; then printf "skip %s (a real folder already exists there)\n" "$$s"; continue; fi; \
		ln -sfn "$(CURDIR)/skills/$$s" "$$dest" && printf "linked %s\n" "$$s"; \
	done

uninstall-skills: ## Remove the skill symlinks created by install-skills.
	@for s in $(SKILLS); do \
		dest="$(HOME)/.claude/skills/$$s"; \
		if [ -L "$$dest" ]; then rm "$$dest" && printf "unlinked %s\n" "$$s"; fi; \
	done

open-project: ## Open the Swift package in Xcode.
	xed .

clean: ## Remove build products.
	swift package clean
	rm -rf "$(APP_BUILD_DIR)"
