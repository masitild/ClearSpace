CLANG_CACHE := /tmp/clang-mc
SWIFT_CACHE := /tmp/swift-mc
SWIFT_HOME := /tmp/swift-home
SCRATCH := /tmp/clearspace-build
SWIFT_ENV := CLANG_MODULE_CACHE_PATH=$(CLANG_CACHE) HOME=$(SWIFT_HOME)

.PHONY: test-hooks test-swift test build app run

test-hooks:
	python3 -m unittest discover -s tests -v

test-swift:
	mkdir -p $(CLANG_CACHE) $(SWIFT_CACHE) $(SWIFT_HOME) $(SCRATCH)
	$(SWIFT_ENV) swift run --disable-sandbox --scratch-path $(SCRATCH) -Xswiftc -module-cache-path -Xswiftc $(SWIFT_CACHE) ClearSpaceTestRunner

test: test-hooks test-swift

build:
	mkdir -p $(CLANG_CACHE) $(SWIFT_CACHE) $(SWIFT_HOME) $(SCRATCH)
	$(SWIFT_ENV) swift build --disable-sandbox --scratch-path $(SCRATCH) --product ClearSpaceApp -Xswiftc -module-cache-path -Xswiftc $(SWIFT_CACHE)

app:
	bash scripts/build_app.sh

run: app
	open build/ClearSpace.app
