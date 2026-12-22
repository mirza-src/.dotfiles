.DEFAULT_GOAL := help
.PHONY: help bootstrap apk install test dev linux clean

APP := $(shell awk '/^name:[[:space:]]*/ { print $$2; exit }' pubspec.yaml 2>/dev/null)
DEVENV_ROOT_FILE := $(CURDIR)/.devenv/root
NIX_DEV := mkdir -p "$(CURDIR)/.devenv" && printf %s "$(CURDIR)" >"$(DEVENV_ROOT_FILE)" && nix develop --override-input devenv-root "file+file://$(DEVENV_ROOT_FILE)" -c

help:
	@echo "Targets:"
	@echo "  make bootstrap  Scaffold Flutter app and patch Android release signing (APP_NAME, ORG)"
	@echo "  make apk        Build signed release APK to dist/<app>.apk"
	@echo "  make install    Build APK (unless SKIP_BUILD=1 and APK exists) and install via adb"
	@echo "  make test       Run flutter pub get, analyze, and test"
	@echo "  make dev        Run flutter run"
	@echo "  make linux      Build Linux desktop release bundle"
	@echo "  make clean      Remove build/ and dist/"

ifneq ($(IN_NIX_SHELL),)
bootstrap:
	APP_NAME="$(APP_NAME)" ORG="$(ORG)" bootstrap

apk:
	apk

install:
	SKIP_BUILD="$(SKIP_BUILD)" env install

test:
	env test

dev:
	dev

linux:
	linux
else
bootstrap:
	APP_NAME="$(APP_NAME)" ORG="$(ORG)" $(NIX_DEV) bootstrap

apk:
	$(NIX_DEV) apk

install:
	SKIP_BUILD="$(SKIP_BUILD)" $(NIX_DEV) install

test:
	$(NIX_DEV) test

dev:
	$(NIX_DEV) dev

linux:
	$(NIX_DEV) linux
endif

clean:
	rm -rf build dist
	@if [ -n "$(APP)" ]; then echo "Cleaned $(APP) build outputs"; fi
