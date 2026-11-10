# Bass visualiser — developer entry points. Everything goes through SwiftPM (no Xcode project).
#
#   make build   debug build of all targets
#   make test    run the Swift Testing suite
#   make run     build a fast native debug .app and launch it
#   make app     universal release .app → dist/
#   make dmg     universal release .app + .dmg → dist/
#   make icon    regenerate packaging/AppIcon.icns
#   make format  swift-format the sources in place
#   make clean   remove build products

SWIFT := ./scripts/swiftw
APP   := dist/Bass visualiser.app
NATIVE_ARCH := $(shell uname -m)

.PHONY: build test run app dmg icon format lint clean

build:
	$(SWIFT) build

test:
	$(SWIFT) test

run:
	CONFIG=debug ARCHS=$(NATIVE_ARCH) ./scripts/build_app.sh
	-pkill -x BassVisualiser 2>/dev/null; sleep 0.3
	open "$(APP)"

app:
	./scripts/build_app.sh

dmg:
	./scripts/build_dmg.sh

icon:
	./scripts/make_icon.sh

format:
	swift format --in-place --recursive Sources Tests Package.swift

lint:
	swift format lint --recursive Sources Tests Package.swift

clean:
	rm -rf .build dist
