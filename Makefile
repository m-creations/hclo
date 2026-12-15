# SPDX-FileCopyrightText: © 2023 m-creations GmbH
# SPDX-License-Identifier: AGPL-3.0-or-later

# Lisp side of hclo; the C shim builds and tests with `make -C libhclo`.

SBCL ?= sbcl

.PHONY: test build clean

test:
	$(SBCL) --non-interactive --eval '(ql:quickload :hclo/test)'

build:
	$(SBCL) --non-interactive --eval '(ql:quickload :hclo)'

clean:
	rm -rf $(HOME)/.cache/common-lisp/*$(CURDIR)
