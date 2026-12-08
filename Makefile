# solstone-photos-swift — Shared Swift photo sync library for Apple platforms
#
# Five-target contract: install, test, ci, format, clean.
# ci runs hygiene checks plus macOS native and iOS Simulator tests.

CI_IOS_DEST ?= platform=iOS Simulator,name=iPhone 17

.PHONY: install test test-ios ci ci-macos ci-ios hygiene format clean

install:
	@swift package resolve

test:
	@swift test --no-parallel

test-ios ci-ios:
	@log=$$(mktemp "$${TMPDIR:-/tmp}/solstone-photos-swift-ci-ios.XXXXXX"); \
	report_fail() { \
		echo "$$1"; \
		grep -E 'error:|Test Case .* failed|Failing tests:|Executed [0-9]+ tests?|\*\* TEST (FAILED|SUCCEEDED) \*\*' "$$log" | tail -60; \
		echo "ci-ios: full log: $$log"; \
	}; \
	xcodebuild test -scheme solstone-photos-swift-Package -destination '$(CI_IOS_DEST)' > "$$log" 2>&1; \
	status=$$?; \
	if [ "$$status" -ne 0 ]; then \
		report_fail "ci-ios: xcodebuild failed with status $$status"; \
		exit "$$status"; \
	fi; \
	for suite in SolstonePhotosCoreTests.xctest SolstonePhotoKitTests.xctest; do \
		if ! grep -Fq "Test Suite '$$suite' passed" "$$log"; then \
			report_fail "ci-ios: missing passing summary for $$suite"; \
			exit 1; \
		fi; \
	done; \
	grep -A1 -E "Test Suite '(SolstonePhotosCoreTests|SolstonePhotoKitTests)\.xctest' passed" "$$log" | sed 's/^/ci-ios: /'

ci: hygiene ci-macos ci-ios
	@echo "ci: all gates green"

ci-macos:
	@swift build -Xswiftc -warnings-as-errors
	@swift test --no-parallel

hygiene:
	@! grep -rn --include='*.swift' 'nonisolated(unsafe)' Sources/ \
		|| { echo 'hygiene: nonisolated(unsafe) is forbidden'; exit 1; }
	@! grep -rn --include='*.swift' 'DispatchQueue.main.async' Sources/ \
		|| { echo 'hygiene: DispatchQueue.main.async is forbidden'; exit 1; }
	@! grep -rn --include='*.swift' -E 'systemUptime|mach_absolute_time' Sources/ \
		|| { echo 'hygiene: boot-time APIs are forbidden'; exit 1; }
	@! grep -rn --include='*.swift' -E '(^|[^_[:alnum:]])print\(' Sources/ \
		|| { echo 'hygiene: print() is forbidden in Sources/'; exit 1; }
	@! grep -rn --include='*.swift' -E '^import (Photos|UIKit|AppKit|SwiftUI)\b' Sources/SolstonePhotosCore/ \
		|| { echo 'hygiene: SolstonePhotosCore must not import Photos/UIKit/AppKit/SwiftUI'; exit 1; }
	@missing=$$(find Sources -name '*.swift' -exec grep -L 'SPDX-License-Identifier: AGPL-3.0-only' {} +); \
		if [ -n "$$missing" ]; then echo "hygiene: missing SPDX header: $$missing"; exit 1; fi
	@test ! -d .github/workflows \
		|| { echo 'hygiene: .github/workflows is not used in this repo'; exit 1; }
	@echo "hygiene: clean"

format:
	@swift format --recursive --in-place Sources Tests 2>/dev/null \
		|| echo "format: swift format unavailable; skipped"

clean:
	@rm -rf .build DerivedData
