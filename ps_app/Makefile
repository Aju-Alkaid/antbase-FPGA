CC ?= cc
CFLAGS ?= -O2 -std=c11 -Wall -Wextra -Wpedantic
TARGET ?= antbase-server

.PHONY: all
all: $(TARGET)

SOURCES = src/server.c src/protocol.c src/capture.c
HEADERS = src/protocol.h src/capture.h

$(TARGET): $(SOURCES) $(HEADERS)
	mkdir -p "$(@D)"
	$(CC) $(CPPFLAGS) $(CFLAGS) $(LDFLAGS) -o "$@" $(SOURCES) $(LDLIBS)
