PREFIX ?= /usr/local

build:
	swift build -c release

install: build
	install -d "$(PREFIX)/bin"
	install .build/release/conform "$(PREFIX)/bin/conform"
	@echo "Installed. Run 'conform setup' to add Conform to the Quick Actions menu in Finder."

uninstall:
	-"$(PREFIX)/bin/conform" uninstall
	rm -f "$(PREFIX)/bin/conform"

test:
	scripts/smoke-test.sh

clean:
	rm -rf .build

.PHONY: build install uninstall test clean
