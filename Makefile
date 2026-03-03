PREFIX ?= /usr/local

.PHONY: build install clean

build:
	swift build -c release

install: build
	install -d $(PREFIX)/bin
	install .build/release/miccam-check $(PREFIX)/bin/miccam-check

clean:
	rm -rf .build
