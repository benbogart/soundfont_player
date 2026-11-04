SIM_DEST ?= generic/platform=iOS Simulator
SCHEME    = SoundFontPlayer

.PHONY: project build-sim test clean archive export upload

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

ARCHIVE = build/SoundFontPlayer.xcarchive
# Optional App Store Connect API key for export/upload without Xcode's signed-in Apple ID:
#   make export ASC_KEY_PATH=~/.private_keys/AuthKey_XXXX.p8 ASC_KEY_ID=XXXX ASC_ISSUER_ID=uuid
ifneq ($(ASC_KEY_PATH),)
AUTH = -authenticationKeyPath $(ASC_KEY_PATH) -authenticationKeyID $(ASC_KEY_ID) -authenticationKeyIssuerID $(ASC_ISSUER_ID)
endif

archive: project      ## Release archive for App Store Connect (needs signing)
	xcodebuild -project SoundFontPlayer.xcodeproj -scheme $(SCHEME) \
	  -configuration Release -destination 'generic/platform=iOS' \
	  -archivePath $(ARCHIVE) -allowProvisioningUpdates archive

export:               ## Export the archive to build/export/*.ipa (no upload)
	xcodebuild -exportArchive -archivePath $(ARCHIVE) \
	  -exportOptionsPlist Release/ExportOptions.plist \
	  -exportPath build/export -allowProvisioningUpdates $(AUTH)

upload:               ## Export + upload to App Store Connect via the Apple ID signed into Xcode
	xcodebuild -exportArchive -archivePath $(ARCHIVE) \
	  -exportOptionsPlist Release/ExportOptions-upload.plist \
	  -exportPath build/upload -allowProvisioningUpdates $(AUTH)

# Fallback when only an App Store Connect API key is available:
#   make export
#   xcrun altool --upload-app -f build/export/*.ipa -t ios \
#     --apiKey $ASC_API_KEY_ID --apiIssuer $ASC_API_ISSUER

clean:
	rm -rf SoundFontPlayer.xcodeproj DerivedData build
