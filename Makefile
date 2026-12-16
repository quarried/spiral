CXXFLAGS ?= -O2
FLAGS = -std=c++17 -Wall -Wextra -pthread $(CXXFLAGS)
CORE = src/scan.cpp src/map.cpp src/palette.cpp src/journal.cpp src/log.cpp src/listing.cpp src/navigation.cpp
HEADERS = src/spiral.hpp src/journal.hpp src/listing.hpp
VERSION = 1.2
PREFIX ?= $(HOME)/.local
SOURCE = dist/Spiral-$(VERSION)-source.tar.gz
SITE = dist/Spiral-$(VERSION)-site.tar.gz

.PHONY: all run install test test-ui bench release source site version test-install
ifeq ($(shell uname -s),Darwin)
SHA256 = shasum -a 256
TAR_OWNER = --uid 0 --gid 0
BUNDLE = Spiral.app
APP = $(BUNDLE)/Contents
BIN = $(APP)/MacOS/spiral
MAC_SOURCES = src/mac.mm src/mac_map.mm
MACFLAGS = -mmacosx-version-min=12.0 -fobjc-arc
TESTLIBS = -framework CoreServices
MACLIBS = $(TESTLIBS) -framework AppKit -framework QuartzCore -framework Quartz
SIGN_IDENTITY ?= -
ARCHIVE = dist/Spiral-$(VERSION)-macOS-universal.zip
UI_TEST = build/mac-tests

all: $(APP)/_CodeSignature/CodeResources

$(APP)/_CodeSignature/CodeResources: $(BIN) $(APP)/Resources/Spiral.icns $(APP)/Info.plist
	codesign --force --sign - "$(BUNDLE)"

$(BIN): $(CORE) $(MAC_SOURCES) $(HEADERS) src/mac.hpp src/mac_main.mm Makefile build/flags
	@mkdir -p $(@D)
	$(CXX) $(FLAGS) $(MACFLAGS) $(ARCHFLAGS) $(CORE) $(MAC_SOURCES) src/mac_main.mm $(MACLIBS) -o $@
	strip -x $@

$(APP)/Resources/Spiral.icns: assets/Spiral.icns
	@mkdir -p $(@D)
	cp $< $@

$(APP)/Info.plist: assets/Info.plist
	@mkdir -p $(@D)
	cp $< $@

run: all
	open Spiral.app

$(UI_TEST): $(CORE) $(HEADERS) $(MAC_SOURCES) src/mac.hpp tests/mac.mm Makefile build/flags
	@mkdir -p build
	$(CXX) $(FLAGS) -UNDEBUG -Isrc $(MACFLAGS) $(CORE) $(MAC_SOURCES) tests/mac.mm $(MACLIBS) -o $@

release: test
	@stage=$$(mktemp -d build/release.XXXXXXXX) && \
	    $(MAKE) mac-archive BUNDLE="$$stage/Spiral.app" ARCHFLAGS="-arch arm64 -arch x86_64"

.PHONY: mac-archive
mac-archive: all
	plutil -lint $(APP)/Info.plist
	test "$$(plutil -extract CFBundleShortVersionString raw $(APP)/Info.plist)" = "$(VERSION)"
	lipo $(BIN) -verify_arch arm64 x86_64
ifeq ($(SIGN_IDENTITY),-)
	@echo "Local ad hoc signature. No Developer ID was specified."
else
	codesign --force --options runtime --timestamp --sign "$(SIGN_IDENTITY)" "$(BUNDLE)"
endif
	codesign --verify --strict --verbose=2 "$(BUNDLE)"
	@mkdir -p dist
	ditto -c -k --keepParent --norsrc "$(BUNDLE)" $(ARCHIVE)
	unzip -tq $(ARCHIVE)
	cd dist && $(SHA256) $(notdir $(ARCHIVE)) > $(notdir $(ARCHIVE)).sha256
else
SHA256 = sha256sum
TAR_OWNER = --owner=0 --group=0
GTK_SOURCES = src/linux.cpp src/gtk_view.cpp src/gtk_trash.cpp
GTK = $$(pkg-config --cflags --libs gtk4)
ARCHIVE = dist/Spiral-$(VERSION)-Linux-$(shell uname -m).tar.gz
UI_TEST = build/gtk-tests

all: spiral

spiral: $(CORE) $(GTK_SOURCES) src/linux_main.cpp src/gtk.hpp $(HEADERS) Makefile build/flags
	$(CXX) $(FLAGS) $(CORE) $(GTK_SOURCES) src/linux_main.cpp $(GTK) -o $@
	strip $@

run: all
	./spiral

install: all
	install -Dm755 spiral "$(DESTDIR)$(PREFIX)/bin/spiral"
	install -Dm644 assets/io.spiral.DiskUsage.desktop "$(DESTDIR)$(PREFIX)/share/applications/io.spiral.DiskUsage.desktop"
	install -Dm644 assets/spiral.svg "$(DESTDIR)$(PREFIX)/share/icons/hicolor/scalable/apps/io.spiral.DiskUsage.svg"

$(UI_TEST): $(CORE) $(HEADERS) $(GTK_SOURCES) src/gtk.hpp tests/linux.cpp Makefile build/flags
	@mkdir -p build
	$(CXX) $(FLAGS) -UNDEBUG -Isrc $(CORE) $(GTK_SOURCES) tests/linux.cpp $(GTK) -o $@

release: test
	$(MAKE) -B install DESTDIR="$(CURDIR)/build/package" PREFIX=/usr
	desktop-file-validate build/package/usr/share/applications/io.spiral.DiskUsage.desktop
	@mkdir -p dist
	tar $(TAR_OWNER) --numeric-owner -czf $(ARCHIVE) -C build/package usr/bin/spiral usr/share/applications/io.spiral.DiskUsage.desktop usr/share/icons/hicolor/scalable/apps/io.spiral.DiskUsage.svg
	cd dist && $(SHA256) $(notdir $(ARCHIVE)) > $(notdir $(ARCHIVE)).sha256
endif

.PHONY: force
force:

build/flags: force
	@mkdir -p build
	@printf '%s\n' '$(CXX) $(FLAGS) $(MACFLAGS) $(ARCHFLAGS)' > $@.tmp
	@cmp -s $@.tmp $@ || mv $@.tmp $@

build/core-tests: $(CORE) $(HEADERS) tests/core.cpp Makefile build/flags
	@mkdir -p build
	$(CXX) $(FLAGS) -UNDEBUG -Isrc $(CORE) tests/core.cpp $(TESTLIBS) -o $@

test: build/core-tests
	./build/core-tests

test-ui: $(UI_TEST)
	./$(UI_TEST)

bench: build/core-tests
	./build/core-tests --bench

source:
	@mkdir -p dist
	COPYFILE_DISABLE=1 tar --format=ustar $(TAR_OWNER) --numeric-owner -czf $(SOURCE) Makefile .clang-format .gitignore README.md LICENSE CHANGELOG.md .github/workflows/ci.yml site/index.php site/install.sh tests/installer.py \
	    assets/Info.plist assets/Spiral.icns assets/spiral.svg assets/io.spiral.DiskUsage.desktop docs/spiral.png \
	    $(CORE) $(HEADERS) src/mac.hpp src/mac.mm src/mac_map.mm src/mac_main.mm \
	    src/gtk.hpp src/linux.cpp src/gtk_view.cpp src/gtk_trash.cpp src/linux_main.cpp tests/core.cpp tests/linux.cpp tests/mac.mm
	cd dist && $(SHA256) $(notdir $(SOURCE)) > $(notdir $(SOURCE)).sha256

version:
	@echo $(VERSION)

site: source
	@mkdir -p dist/site
	cp site/index.php site/install.sh assets/spiral.svg dist/site/
	cp $(SOURCE) dist/site/source.tar.gz
	COPYFILE_DISABLE=1 tar --format=ustar $(TAR_OWNER) --numeric-owner -czf $(SITE) -C dist/site index.php install.sh source.tar.gz spiral.svg
	cd dist && $(SHA256) $(notdir $(SITE)) > $(notdir $(SITE)).sha256

test-install: site
	php -l site/index.php
	sh -n site/install.sh
	python3 tests/installer.py
