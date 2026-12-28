APP = .build/DeskPet.app

.PHONY: app run test
app:
	swift build
	mkdir -p $(APP)/Contents/MacOS
	cp Info.plist $(APP)/Contents/
	cp .build/debug/DeskPet $(APP)/Contents/MacOS/
	codesign --force --sign - $(APP)

run: app
	open $(APP)

test:
	mkdir -p .build
	swiftc -target $(shell uname -m)-apple-macosx13.0 -parse-as-library $(filter-out Sources/DeskPet/Main.swift,$(wildcard Sources/DeskPet/*.swift)) Tests/DeskPetTests/DeskPetTests.swift -o .build/DeskPetTests
	.build/DeskPetTests
