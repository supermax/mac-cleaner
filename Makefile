# Shortcuts for the scripts in scripts/.
.PHONY: build install test test-all package run clean

build:      ## Build and sign dist/DevSpace.app
	./scripts/build-app.sh

install:    ## Build, then install to /Applications and open it
	./scripts/build-app.sh
	./scripts/install-app.sh

test:       ## Build and run the unit tests
	./scripts/test.sh

test-all:   ## Unit tests, app build, signature check and installer tests (what CI runs)
	./scripts/test.sh --all

package:    ## Build and zip the app into dist/
	./scripts/package-app.sh

run:        ## Run from source without an app bundle
	swift run DevSpace

clean:
	rm -rf .build dist
