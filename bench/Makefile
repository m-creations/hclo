CC     ?= cc
CFLAGS += -O2 -DH2O_USE_EPOLL=1 -I/usr/local/include
LDLIBS += -L/usr/local/lib -lh2o-evloop -lssl -lcrypto -lz -lpthread -ldl -lm

raw_h2o_echo: raw_h2o_echo.c
	$(CC) $(CFLAGS) -o $@ raw_h2o_echo.c $(LDLIBS)

clean:
	rm -f raw_h2o_echo
