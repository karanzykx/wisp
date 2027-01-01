# Shortcuts for the scripts that CI runs. Each one also works by itself.
.PHONY: build lint test

build:
	scripts/build.sh

lint:
	shellcheck -s bash engine/wisp.sh scripts/*.sh tests/*.sh

test:
	/bin/bash engine/wisp.sh --self-test
	/bin/bash tests/e2e.sh
	/bin/bash tests/apps.sh
	/bin/bash tests/update.sh
	/bin/bash tests/app.sh
