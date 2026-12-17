# OmniPresence — build, sign and run the menu-bar app.
#   make build    build + assemble + sign build/OmniPresence.app
#   make run      build, quit the running instance, open the fresh build
#   make install  build, copy to ~/Applications, open it
#   make test     swift test
#   make icon     regenerate Resources/AppIcon.icns from assets/icon.svg
#   make logs     open the log folder
#   make clean    remove build products
# Override the signing identity with: make build SIGN_IDENTITY="Apple Development: …"

APP_NAME    := OmniPresence
BUNDLE_ID   := com.omnipresence.mac
APP         := build/$(APP_NAME).app
INSTALL_DIR := $(HOME)/Applications

export SIGN_IDENTITY

.PHONY: build run install test clean icon logs

build:
	@scripts/build-app.sh

run: build
	@scripts/quit-app.sh $(BUNDLE_ID)
	open "$(APP)"

install: build
	@scripts/quit-app.sh $(BUNDLE_ID)
	@mkdir -p "$(INSTALL_DIR)"
	rm -rf "$(INSTALL_DIR)/$(APP_NAME).app"
	ditto "$(APP)" "$(INSTALL_DIR)/$(APP_NAME).app"
	open "$(INSTALL_DIR)/$(APP_NAME).app"
	@echo "Installed $(INSTALL_DIR)/$(APP_NAME).app"

test:
	swift test

icon:
	@scripts/make-icon.sh

logs:
	@mkdir -p "$(HOME)/Library/Logs/$(APP_NAME)"
	open "$(HOME)/Library/Logs/$(APP_NAME)"

clean:
	rm -rf build .build
