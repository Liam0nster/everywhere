.PHONY: build test app dmg install icon clean

build:
	swift build

test:
	swift test

app:
	scripts/build-app.sh

dmg: app
	scripts/make-dmg.sh

install:
	scripts/install.sh

icon:
	swift scripts/make-icon.swift

clean:
	rm -rf .build build
