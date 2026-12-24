CLANG_CACHE := /tmp/clang-mc
SWIFT_CACHE := /tmp/swift-mc
SWIFT_HOME := /tmp/swift-home
SCRATCH := /tmp/clearspace-build
SWIFT_ENV := CLANG_MODULE_CACHE_PATH=$(CLANG_CACHE) HOME=$(SWIFT_HOME)

.PHONY: test-hooks test-mcp test-swift test build mcp app run

test-hooks:
	python3 -m unittest tests/test_deletion_guard.py -v

test-mcp: mcp
	python3 -m unittest tests/test_mcp_server.py -v

test-swift:
	mkdir -p $(CLANG_CACHE) $(SWIFT_CACHE) $(SWIFT_HOME) $(SCRATCH)
	$(SWIFT_ENV) swift run --disable-sandbox --scratch-path $(SCRATCH) -Xswiftc -module-cache-path -Xswiftc $(SWIFT_CACHE) ClearSpaceTestRunner

test: test-hooks test-swift test-mcp

build:
	mkdir -p $(CLANG_CACHE) $(SWIFT_CACHE) $(SWIFT_HOME) $(SCRATCH)
	$(SWIFT_ENV) swift build --disable-sandbox --scratch-path $(SCRATCH) --product ClearSpaceApp -Xswiftc -module-cache-path -Xswiftc $(SWIFT_CACHE)

mcp:
	mkdir -p $(CLANG_CACHE) $(SWIFT_CACHE) $(SWIFT_HOME) $(SCRATCH) build
	$(SWIFT_ENV) swift build --disable-sandbox --configuration release --scratch-path /tmp/clearspace-release-build --product ClearSpaceMCP -Xswiftc -module-cache-path -Xswiftc $(SWIFT_CACHE)
	cp -f /tmp/clearspace-release-build/release/ClearSpaceMCP build/ClearSpaceMCP
	chmod +x build/ClearSpaceMCP

app:
	bash scripts/build_app.sh

run: app
	open build/ClearSpace.app
