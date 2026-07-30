# Soundbender — build, bundle, sign, run.
#
# SPM produces the binary; this Makefile assembles it into a proper signed .app.
# A real bundle + a stable signing identity matter here: TCC keys the audio-capture
# grant to the code signature, so an ad-hoc or unsigned build would re-prompt (or
# silently fail) on every rebuild.

APP_NAME  := Soundbender
CONFIG    := debug
SWIFT_BIN := .build/$(CONFIG)/$(APP_NAME)
APP       := build/$(APP_NAME).app
SUPPORT   := Sources/Soundbender/Support

# Must use Xcode's toolchain, not whatever is first on PATH. A swiftly-managed
# standalone toolchain (6.1.3 here) cannot read the Xcode 26 SDK's .swiftinterface
# files, which were built by a newer compiler — it fails deep inside the CoreAudio
# module map with a '_c_standard_library_obsolete' error that looks unrelated.
SWIFT     := TOOLCHAINS=default xcrun swift

# Any Apple Development / Developer ID identity in the keychain works. Falling back to ad-hoc
# ("-") keeps CI working, where there is no keychain identity at all. An ad-hoc bundle builds and
# runs locally but is not distributable: Gatekeeper blocks it on other machines, and TCC keys the
# audio-capture grant to the signature, so the grant does not survive a re-sign.
IDENTITY  ?= $(shell security find-identity -v -p codesigning | \
               awk '/Apple Development|Developer ID Application/ {print $$2; exit}')
SIGN_ID   := $(if $(strip $(IDENTITY)),$(strip $(IDENTITY)),-)

.PHONY: all build bundle sign run probe preview preview-panel dist test stop clean identity

all: sign

identity:
	@if [ "$(SIGN_ID)" = "-" ]; then \
	  echo "No codesigning identity found — signing ad-hoc (not distributable)."; \
	else \
	  echo "Signing identity: $(SIGN_ID)"; \
	fi

build:
	$(SWIFT) build -c $(CONFIG)

bundle: build
	@rm -rf $(APP)
	@mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	@cp $(SWIFT_BIN) $(APP)/Contents/MacOS/$(APP_NAME)
	@cp $(SUPPORT)/Info.plist $(APP)/Contents/Info.plist
	@printf 'APPL????' > $(APP)/Contents/PkgInfo
	@echo "Bundled $(APP)"

sign: identity bundle
	@codesign --force --options runtime \
	  --entitlements $(SUPPORT)/$(APP_NAME).entitlements \
	  --sign "$(SIGN_ID)" \
	  $(APP)
	@codesign --verify --verbose=1 $(APP)

# Launch the app (menu-bar agent; no Dock icon).
run: sign
	@open "$(APP)"

# CoreAudio diagnostics. Runs the binary from inside the signed bundle so stdout stays in the
# terminal while the process keeps its bundle + signature identity, which is what TCC checks.
probe: sign
	@$(APP)/Contents/MacOS/$(APP_NAME) --probe $(ARGS)

# Renders picker chrome in a plain window, which (unlike the menu-bar panel) can be
# screenshotted for visual checks.
preview: sign
	@$(APP)/Contents/MacOS/$(APP_NAME) --preview

# The whole panel in a window, flipping a redirect after 4s to check that the UI observes the
# configuration. ARGS accepts --preview-app / --preview-dest.
preview-panel: sign
	@$(APP)/Contents/MacOS/$(APP_NAME) --preview-panel $(ARGS)

# Launch the way a user would, so TCC attributes the audio-capture request to
# Soundbender itself rather than to the terminal's responsible process.
stop:
	@pkill -x $(APP_NAME) || true

# Zipped bundle for a GitHub release. ditto preserves the signature and symlinks, which
# `zip` does not.
dist: sign
	@mkdir -p dist
	@rm -f dist/$(APP_NAME).zip
	@ditto -c -k --sequesterRsrc --keepParent $(APP) dist/$(APP_NAME).zip
	@echo "dist/$(APP_NAME).zip"

test:
	@$(SWIFT) test

clean:
	@rm -rf .build build dist
