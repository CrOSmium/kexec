CFLAGS ?= -O2 -Wall

.PHONY: all clean

all: redir.so kexecctl

%.so: %.c
	$(CC) $(CFLAGS) -shared -fpic -o $@ $<

kexecctl: kexecctl.c
	$(CC) $(CFLAGS) -o $@ $<

clean:
	rm -f redir.so kexecctl
