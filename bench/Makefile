# SPDX-FileCopyrightText: © 2023 m-creations GmbH
# SPDX-License-Identifier: AGPL-3.0-or-later

CC     ?= cc
CFLAGS += -O2 -DH2O_USE_EPOLL=1 $(shell pkg-config --cflags libh2o-evloop)
LDLIBS += $(shell pkg-config --libs libh2o-evloop) -lssl -lcrypto -lz -lzstd -lbrotlienc -lbrotlidec -lpthread -ldl -lm

.PHONY: test perf build certs libhclo curl h2load clean

test: build libhclo curl
	./smoke_test.sh

# Static curl with HTTP/3, used by the h3 smoke check.
curl:
	../script/download-static-curl.sh

# h2load with HTTP/3, installed as h2load-h3; `make perf` uses it for h1, h2 and h3.
h2load:
	@command -v h2load-h3 >/dev/null || { echo "h2load-h3 not found on PATH"; exit 1; }
	ln -sf $$(command -v h2load-h3) h2load

# One server at a time under h2load; CONCURRENCY and DURATION override -c and -D.
perf: raw_h2o_echo libhclo h2load
	CONCURRENCY=$(CONCURRENCY) DURATION=$(DURATION) ./perf_test.sh

build: raw_h2o_echo raw_h2o_echo_h2 certs

libhclo:
	$(MAKE) -C ../libhclo lib

raw_h2o_echo: raw_h2o_echo.c
	$(CC) $(CFLAGS) -o $@ raw_h2o_echo.c $(LDLIBS)

raw_h2o_echo_h2: raw_h2o_echo_h2.c
	$(CC) $(CFLAGS) -o $@ raw_h2o_echo_h2.c $(LDLIBS)

# Self-signed certificate of the h2 and h3 servers, read from the cwd.
certs: bench_cert.pem

bench_cert.pem:
	openssl req -x509 -newkey rsa:2048 -nodes -keyout bench_key.pem -out bench_cert.pem -days 1 -subj /CN=localhost

clean:
	rm -f raw_h2o_echo raw_h2o_echo_h2 bench_cert.pem bench_key.pem
