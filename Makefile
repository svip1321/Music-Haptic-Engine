# Music Haptic Engine — iOS development commands.
.DEFAULT_GOAL := help
.PHONY: help project build test ios-test ios-uitest clean

help: ## Show this help
	@echo "Music Haptic Engine make targets:"
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2}'

project: ## Regenerate ios/MusicHapticEngine.xcodeproj from ios/project.yml (needs xcodegen)
	@cd ios && xcodegen generate

build: ## Build unsigned iOS Release
	@xcodebuild -workspace ios/MusicHapticEngine.xcworkspace -scheme MusicHapticEngine -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build

test: ios-test ## Run the iOS simulator unit tests

IOS_DESTINATION ?= platform=iOS Simulator,name=iPhone 18 Pro

ios-test: ## Run the iOS unit tests on a simulator (override with IOS_DESTINATION=...)
	@xcodebuild test \
		-workspace ios/MusicHapticEngine.xcworkspace \
		-scheme MusicHapticEngineCoreTests \
		-destination '$(IOS_DESTINATION)'

ios-uitest: ## Run the iOS UI tests on a simulator
	@xcodebuild test \
		-workspace ios/MusicHapticEngine.xcworkspace \
		-scheme MusicHapticEngine \
		-destination '$(IOS_DESTINATION)'

clean: ## Remove local build artifacts
	@swift package clean || true
	@rm -rf .build
