VERSION = 2.2
CXXFLAGS ?= -O2
FLAGS = -std=c++17 -Wall -Wextra -mmacosx-version-min=12.0 -Isrc -Isrc/core $(CXXFLAGS)
TESTS = tests/core.cpp tests/mac.mm
CORE = $(wildcard src/core/*.cpp)
HEADERS = $(wildcard src/*.hpp src/*/*.hpp)
APP_SOURCES = $(wildcard src/*/*.mm)
SOURCES = $(CORE) $(HEADERS) $(APP_SOURCES) src/main.mm
SOURCE = dist/Spiral-$(VERSION)-source.tar.gz
SITE = dist/Spiral-$(VERSION)-site.tar.gz
SITE_ZIP = dist/Spiral-$(VERSION)-site.zip
SITE_SOURCES = site/index.html site/style.css site/copy.js site/build.py site/pages.sh site/install.sh

.DEFAULT_GOAL := all
.PHONY: all run release source site pages version
SHA256 = shasum -a 256
TAR_OWNER = $(if $(findstring GNU,$(shell tar --version)),--owner=0 --group=0,--uid 0 --gid 0)
BUNDLE = Spiral.app
APP = $(BUNDLE)/Contents
BIN = $(APP)/MacOS/spiral
OBJCFLAGS = -fobjc-arc
APPLIBS = -framework Foundation -framework UniformTypeIdentifiers -framework CoreServices \
          -framework CoreGraphics -framework AppKit -framework QuartzCore -framework Quartz
SIGN_IDENTITY ?= -
ARCHIVE = dist/Spiral-$(VERSION)-macOS-universal.zip

OBJDIR = build/$(if $(ARCHFLAGS),universal,native)
objects = $(addprefix $(OBJDIR)/,$(addsuffix .o,$(1)))
APP_OBJECTS = $(call objects,$(CORE) $(APP_SOURCES))

all: $(APP)/_CodeSignature/CodeResources

$(APP)/_CodeSignature/CodeResources: $(BIN) $(APP)/Resources/Spiral.icns $(APP)/Info.plist
	codesign --force --sign - "$(BUNDLE)"

# Universal builds cannot emit a single dependency file for both target architectures.
ifeq ($(ARCHFLAGS),)
DEPS = -MMD -MP -MF $@.d
-include $(addsuffix .d,$(APP_OBJECTS) $(OBJDIR)/src/main.mm.o $(call objects,$(TESTS)))
else
ALL_HEADERS = $(HEADERS)
endif

$(OBJDIR)/%.cpp.o: %.cpp $(ALL_HEADERS) Makefile $(OBJDIR)/flags
	@mkdir -p $(@D)
	$(CXX) $(FLAGS) $(ARCHFLAGS) $(DEPS) -c $< -o $@

$(OBJDIR)/%.mm.o: %.mm $(ALL_HEADERS) Makefile $(OBJDIR)/flags
	@mkdir -p $(@D)
	$(CXX) $(FLAGS) $(OBJCFLAGS) $(ARCHFLAGS) $(DEPS) -c $< -o $@

$(BIN): $(APP_OBJECTS) $(OBJDIR)/src/main.mm.o
	@mkdir -p $(@D)
	$(CXX) $(FLAGS) $(OBJCFLAGS) $(ARCHFLAGS) $^ $(APPLIBS) -o $@
	strip -x $@

$(APP)/Resources/Spiral.icns: assets/Spiral.icns
	@mkdir -p $(@D)
	cp $< $@

$(APP)/Info.plist: assets/Info.plist
	@mkdir -p $(@D)
	cp $< $@

run: all
	open Spiral.app

release:
	@mkdir -p build
	@set -e; stage=$$(mktemp -d build/release.XXXXXXXX); \
	    trap 'rm -rf "$$stage"' EXIT; \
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

.PHONY: force
force:

$(OBJDIR)/flags: force
	@mkdir -p $(@D)
	@set -e; tmp=$$(mktemp "$@.XXXXXXXX"); \
	    printf '%s\n' '$(CXX) $(FLAGS) $(OBJCFLAGS) $(ARCHFLAGS)' > "$$tmp"; \
	    if cmp -s "$$tmp" $@; then rm "$$tmp"; else mv "$$tmp" $@; fi

source:
	@mkdir -p dist
	COPYFILE_DISABLE=1 tar --format=ustar $(TAR_OWNER) --numeric-owner -czf $(SOURCE) \
	    Makefile .clang-format .gitignore README.md LICENSE CHANGELOG.md .github/workflows/ci.yml \
	    assets/Info.plist assets/Spiral.icns assets/spiral.svg \
	    .github/images/disk-map.png $(SITE_SOURCES) tests/install.sh $(SOURCES) $(TESTS)
	cd dist && $(SHA256) $(notdir $(SOURCE)) > $(notdir $(SOURCE)).sha256

version:
	@echo $(VERSION)

site: source
	python3 site/build.py disk.cesa.casa assets/spiral.svg $(SITE_ZIP) $(SOURCE)
	COPYFILE_DISABLE=1 tar --format=ustar $(TAR_OWNER) --numeric-owner -czf $(SITE) -C dist/site .
	cd dist && $(SHA256) $(notdir $(SITE_ZIP)) > $(notdir $(SITE_ZIP)).sha256
	cd dist && $(SHA256) $(notdir $(SITE)) > $(notdir $(SITE)).sha256

pages: site
	sh site/pages.sh $(SITE_ZIP)

.PHONY: test test-core test-ui test-startup test-install
test: test-core test-ui

test-core: $(OBJDIR)/tests/core
	$<

test-ui: $(OBJDIR)/tests/mac
	$<

test-startup: $(OBJDIR)/tests/mac
	$< --startup

test-install:
	sh tests/install.sh

$(OBJDIR)/tests/core: $(call objects,$(CORE)) $(OBJDIR)/tests/core.cpp.o
	$(CXX) $(FLAGS) $^ -framework CoreServices -o $@

$(OBJDIR)/tests/mac: $(APP_OBJECTS) $(OBJDIR)/tests/mac.mm.o
	$(CXX) $(FLAGS) $(OBJCFLAGS) $^ $(APPLIBS) -o $@

# Developer checks are independent of the installer and release toolchain.
.PHONY: format lint analyze
TOOLBIN = $(if $(wildcard build/tools/bin/clang-format),build/tools/bin/)
format:
	$(TOOLBIN)clang-format -i $(SOURCES) $(TESTS)

lint:
	$(TOOLBIN)clang-format --dry-run --Werror $(SOURCES) $(TESTS)
	$(TOOLBIN)shellcheck site/install.sh site/pages.sh tests/install.sh
	sh -n site/install.sh
	sh -n site/pages.sh

ANALYZER = clang++ --analyze -Xanalyzer -analyzer-werror -o /dev/null $(FLAGS)
analyze:
	@set -e; for file in $(CORE); do echo "$$file"; $(ANALYZER) "$$file"; done
	@set -e; for file in $(APP_SOURCES) src/main.mm; do echo "$$file"; $(ANALYZER) $(OBJCFLAGS) "$$file"; done
