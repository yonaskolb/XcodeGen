TOOL_NAME = XcodeGen
export EXECUTABLE_NAME = xcodegen
VERSION = 2.49.1

PREFIX ?= /usr/local
DESTDIR ?=
INSTALL_PATH = $(PREFIX)/bin/$(EXECUTABLE_NAME)
SHARE_PATH = $(PREFIX)/share/$(EXECUTABLE_NAME)
CURRENT_PATH = $(PWD)
REPO = https://github.com/yonaskolb/$(TOOL_NAME)
SWIFT_BUILD_FLAGS = --disable-sandbox -c release
ifeq ($(shell uname -s),Darwin)
	SWIFT_BUILD_FLAGS += --arch arm64 --arch x86_64
endif
BUILD_PATH = $(shell swift build $(SWIFT_BUILD_FLAGS) --show-bin-path)
EXECUTABLE_PATH = $(BUILD_PATH)/$(EXECUTABLE_NAME)

.PHONY: install build uninstall format_code release

install: build
	mkdir -p "$(DESTDIR)$(PREFIX)/bin"
	cp -f "$(EXECUTABLE_PATH)" "$(DESTDIR)$(INSTALL_PATH)"
	mkdir -p "$(DESTDIR)$(SHARE_PATH)"
	rm -rf "$(DESTDIR)$(SHARE_PATH)/SettingPresets"
	cp -R "$(CURRENT_PATH)/SettingPresets" "$(DESTDIR)$(SHARE_PATH)/SettingPresets"

build:
	swift build $(SWIFT_BUILD_FLAGS)

uninstall:
	rm -f "$(DESTDIR)$(INSTALL_PATH)"
	rm -rf "$(DESTDIR)$(SHARE_PATH)"

format_code:
	swiftformat .

release:
	sed -i '' 's|\(let version = Version("\)\(.*\)\(")\)|\1$(VERSION)\3|' Sources/XcodeGen/main.swift
	sed -i '' 's|\(.package(url: "https://github.com/yonaskolb/XcodeGen.git", from: "\)\(.*\)\(")\)|\1$(VERSION)\3|' README.md

	git add .
	git commit -m "Update to $(VERSION)"
	#git tag $(VERSION)

publish: archive
	echo "published $(VERSION)"

archive: build
	./scripts/archive.sh "$(EXECUTABLE_PATH)"
	rm -f $(EXECUTABLE_NAME).artifactbundle.zip
	swift package plugin --allow-writing-to-package-directory generate-artifact-bundle \
		--package-version $(VERSION) \
		--executable-name $(EXECUTABLE_NAME) \
		--build-config release \
		--universal-binary-folder "$(BUILD_PATH)" \
		--include-resource-path LICENSE
	@unzip -l $(EXECUTABLE_NAME).artifactbundle.zip | grep -q "bin/$(EXECUTABLE_NAME)$$" \
		|| (echo "error: $(EXECUTABLE_NAME).artifactbundle.zip does not contain the $(EXECUTABLE_NAME) binary" && exit 1)
