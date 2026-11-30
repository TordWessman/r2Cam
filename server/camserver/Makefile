CC      ?= cc
CFLAGS  ?= -O2 -Wall -Wextra
PREFIX  ?= /usr/local

camserver: camserver.c
	$(CC) $(CFLAGS) -o $@ $<

install: camserver
	install -m 0755 camserver $(PREFIX)/bin/camserver
	install -m 0644 camserver.service /etc/systemd/system/camserver.service
	[ -f /etc/default/camserver ] || install -m 0644 camserver.default /etc/default/camserver
	systemctl daemon-reload

uninstall:
	-systemctl disable --now camserver
	rm -f $(PREFIX)/bin/camserver /etc/systemd/system/camserver.service
	systemctl daemon-reload

clean:
	rm -f camserver

.PHONY: install uninstall clean
