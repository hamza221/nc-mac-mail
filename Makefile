# SPDX-FileCopyrightText: Hamza Mahjoubi
# SPDX-License-Identifier: AGPL-3.0-or-later

.DEFAULT_GOAL := help
SHELL := /bin/bash

PACKAGES := NCMailCore NCMailNet NCMailStore NCMailSync NCMailTestSupport

# Warnings are errors, and the flag lives here rather than in the manifests.
# SwiftPM applies -Xswiftc to the root package's own targets and not to its
# dependencies, so GRDB's warnings stay GRDB's problem. ADR-0016 has the rest.
SWIFTFLAGS := -Xswiftc -warnings-as-errors

# SUPPRESS_WARNINGS=NO no longer has to be here for the app to build --
# NextcloudUI stopped setting .treatAllWarnings(as: .error) in 1e753cb, and bare
# xcodebuild works again. It stays for the other reason: Xcode hands package
# targets -suppress-warnings, so without it our own packages' warnings are
# invisible in an app build. ADR-0016.
XCODEFLAGS := -project NextcloudMail.xcodeproj -scheme NextcloudMail \
	-destination 'platform=macOS' SUPPRESS_WARNINGS=NO

# The toolchain ships swift-format as a subcommand of `swift`. There is no
# standalone `swift-format` binary to install, and invoking one is the most
# common way this Makefile gets broken by a well-meaning edit.
FORMAT_PATHS := Packages/*/Package.swift Packages/*/Sources Packages/*/Tests NextcloudMail NextcloudMailTests \
	NextcloudMailShared NextcloudMailWidgets NextcloudMailShare

# The local dev server (nextcloud-docker-dev): `make dev` signs a Debug build straight into it,
# and the live-test targets point every suite at it. Override on the command line, e.g.
# `make dev DEV_SERVER=http://nextcloud2.local`. ADR-0110.
DEV_SERVER ?= http://nextcloud.local
DEV_USER ?= admin
DEV_PASSWORD ?= admin
DEV_SETTINGS := NCMAIL_DEV_SERVER=$(DEV_SERVER) NCMAIL_DEV_USER=$(DEV_USER) \
	NCMAIL_DEV_PASSWORD=$(DEV_PASSWORD)

# Every NCMAIL_LIVE_* switch that takes the server, plus the login they share. Live suites
# open sockets and write to the server (definition-of-done.md), so they only run on request.
LIVE_SERVER_VARS := DAV MIRROR SYNC SHELL NOTIFY COMPOSER PEOPLE CONTACTS CALENDAR
LIVE_ENV := $(foreach v,$(LIVE_SERVER_VARS),NCMAIL_LIVE_$(v)=$(DEV_SERVER)) \
	NCMAIL_LIVE_USER=$(DEV_USER) NCMAIL_LIVE_PASSWORD=$(DEV_PASSWORD)

# Swift 6.3's default build system links NCMailNetTests with NCMailNet.o twice
# (the target is reached both directly and through NCMailTestSupport) and the
# link fails with duplicate symbols. The classic build system links it once.
BUILDSYS := --build-system native

.PHONY: help
help: ## Show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

.PHONY: setup
setup: ## Resolve dependencies and check the tools are installed
	@for tool in swiftlint xcodebuild; do \
		command -v $$tool >/dev/null || { echo "missing: $$tool"; exit 1; }; \
	done
	@swift format --version >/dev/null || { echo "missing: swift format"; exit 1; }
	@for p in $(PACKAGES); do echo "resolving $$p"; (cd Packages/$$p && swift package resolve); done
	@xcodebuild $(XCODEFLAGS) -resolvePackageDependencies >/dev/null
	@echo "ready. Xcode $$(cat .xcode-version) expected; $$(xcodebuild -version | head -1) installed."

.PHONY: build
build: ## Build every package, warnings as errors
	@for p in $(PACKAGES); do echo "== $$p"; (cd Packages/$$p && swift build $(BUILDSYS) $(SWIFTFLAGS)) || exit 1; done

.PHONY: test
test: ## Run every package's tests, warnings as errors
	@for p in $(PACKAGES); do echo "== $$p"; (cd Packages/$$p && swift test $(BUILDSYS) $(SWIFTFLAGS)) || exit 1; done

.PHONY: test-tsan
test-tsan: ## Run every package's tests under Thread Sanitizer
	@for p in $(PACKAGES); do echo "== $$p"; (cd Packages/$$p && swift test $(BUILDSYS) --sanitize=thread) || exit 1; done

.PHONY: build-app
build-app: ## Build the app target with xcodebuild
	xcodebuild $(XCODEFLAGS) build

.PHONY: test-app
# One at a time: hundreds of suites that all need the main actor starve each other, and then tests with
# windows and waits miss their limits. Measured with 1,276 tests: 100 s and a few failures in parallel,
# 340 s and none like this.
test-app: ## Run the app target's unit tests with xcodebuild
	xcodebuild $(XCODEFLAGS) -parallel-testing-enabled NO test

.PHONY: app
app: build-app ## Build the app and launch it
	open "$$(xcodebuild $(XCODEFLAGS) -showBuildSettings 2>/dev/null \
		| awk -F' = ' '/ BUILT_PRODUCTS_DIR =/ {print $$2}' | head -1)/NextcloudMail.app"

.PHONY: dev
dev: ## Build Debug signed into DEV_SERVER (default http://nextcloud.local) and launch it
	xcodebuild $(XCODEFLAGS) -configuration Debug $(DEV_SETTINGS) build
	open "$$(xcodebuild $(XCODEFLAGS) -configuration Debug -showBuildSettings 2>/dev/null \
		| awk -F' = ' '/ BUILT_PRODUCTS_DIR =/ {print $$2}' | head -1)/NextcloudMail.app"

.PHONY: test-live
test-live: ## Run every package's live tests against DEV_SERVER (writes to the server)
	@for p in $(PACKAGES); do echo "== $$p"; \
		(cd Packages/$$p && env $(LIVE_ENV) swift test $(BUILDSYS) $(SWIFTFLAGS)) || exit 1; done

.PHONY: test-app-live
test-app-live: ## Run the app target's live tests against DEV_SERVER (writes to the server)
	env $(addprefix TEST_RUNNER_,$(LIVE_ENV)) xcodebuild $(XCODEFLAGS) test

.PHONY: lint
lint: lint-format lint-swiftlint ## Run every lint check

.PHONY: lint-format
lint-format: ## Check formatting without writing
	swift format lint --strict --recursive --parallel $(FORMAT_PATHS)

.PHONY: lint-swiftlint
lint-swiftlint: ## Check the invariants in .swiftlint.yml
	swiftlint lint --strict

.PHONY: lint-reuse
lint-reuse: ## Check REUSE/SPDX compliance (needs `pipx install reuse`)
	reuse lint

.PHONY: format
format: ## Apply formatting in place
	swift format --in-place --recursive --parallel $(FORMAT_PATHS)

.PHONY: clean
clean: ## Remove build products
	rm -rf build
	@for p in $(PACKAGES); do rm -rf Packages/$$p/.build; done
