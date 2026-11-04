SIM_DEST ?= generic/platform=iOS Simulator
SCHEME    = SoundFontPlayer

.PHONY: project build-sim test clean

project:              ## Regenerate SoundFontPlayer.xcodeproj from project.yml
	xcodegen generate

build-sim: project    ## Build app + AUv3 for the iOS simulator (no signing needed)
	xcodebuild -project SoundFontPlayer.xcodeproj -scheme $(SCHEME) \
	  -destination '$(SIM_DEST)' -configuration Debug \
	  CODE_SIGNING_ALLOWED=NO build

test:                 ## Run SoundFontKit unit tests on the simulator
	xcodebuild -project SoundFontPlayer.xcodeproj -scheme $(SCHEME) \
	  -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' \
	  CODE_SIGNING_ALLOWED=NO test

clean:
	rm -rf SoundFontPlayer.xcodeproj DerivedData build
