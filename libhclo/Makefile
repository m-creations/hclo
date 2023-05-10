CC     ?= cc
CFLAGS += -Wall -Wextra -DH2O_USE_EPOLL=1 -Isrc $(shell pkg-config --cflags libh2o-evloop)
LDLIBS += $(shell pkg-config --libs libh2o-evloop) -lssl -lcrypto -lz -lpthread -ldl -lm

BUILD := build

.PHONY: test lib clean

test: $(BUILD)/test_hello
	$(BUILD)/test_hello

lib: $(BUILD)/libhclo.so

$(BUILD)/test_hello: test/test_hello.c src/hclo.c src/hclo.h
	@mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -o $@ test/test_hello.c src/hclo.c $(LDLIBS)

$(BUILD)/libhclo.so: src/hclo.c src/hclo.h
	@mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -fPIC -shared -o $@ src/hclo.c $(LDLIBS)

clean:
	rm -rf $(BUILD)
