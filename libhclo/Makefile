# SPDX-FileCopyrightText: © 2023 m-creations GmbH
# SPDX-License-Identifier: AGPL-3.0-or-later

CC     ?= cc
CFLAGS += -Wall -Wextra -DH2O_USE_EPOLL=1 -Isrc $(shell pkg-config --cflags libh2o-evloop)
# the .pc file of libh2o-evloop declares no private libs: name brotli and zstd
LDLIBS += $(shell pkg-config --libs libh2o-evloop) -lssl -lcrypto -lz -lzstd -lbrotlienc -lbrotlidec -lpthread -ldl -lm

BUILD := build

TESTS := test_dispatch test_deferred_responses test_streaming_responses test_async_worker_pool test_tls_listener test_tls_configuration test_quic_listener

.PHONY: test lib clean

test: $(addprefix $(BUILD)/,$(TESTS))
	@for t in $(TESTS); do echo "=== $$t ==="; $(BUILD)/$$t || exit 1; done

SONAME := libhclo.so.0

lib: $(BUILD)/libhclo.so

$(BUILD)/test_%: test/test_%.c src/hclo.c src/hclo.h test/minunit.h test/test_helpers.h
	@mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -o $@ test/test_$*.c src/hclo.c $(LDLIBS)

$(BUILD)/$(SONAME): src/hclo.c src/hclo.h
	@mkdir -p $(BUILD)
	$(CC) $(CFLAGS) $(LDFLAGS) -fPIC -shared -Wl,-soname,$(SONAME) -o $@ src/hclo.c $(LDLIBS)

$(BUILD)/libhclo.so: $(BUILD)/$(SONAME)
	ln -sf $(SONAME) $@

clean:
	rm -rf $(BUILD)
