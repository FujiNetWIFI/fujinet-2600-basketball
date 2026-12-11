# Atari 2600 Basketball netplay relay -- C implementation. The Python server
# (../bk_relay_server.py) stays canonical; tools/server_diff.py holds this
# binary to it.

CC       ?= cc
CFLAGS   ?= -std=c11 -O2 -g -Wall -Wextra -Wshadow -Wvla -Wpointer-arith
CPPFLAGS += -D_GNU_SOURCE
LDLIBS   := -lpthread -lm

TARGET := bk-relay
SRCS   := src/bk-relay.c src/lobby.c
HDRS   := src/lobby.h

.PHONY: all strict asan clean

all: $(TARGET)

$(TARGET): $(SRCS) $(HDRS)
	$(CC) $(CFLAGS) $(CPPFLAGS) -o $@ $(SRCS) $(LDLIBS)

strict: CFLAGS += -Werror
strict: clean $(TARGET)

asan: CFLAGS := -std=c11 -O1 -g -Wall -Wextra -Wshadow \
                -fsanitize=address,undefined -fno-omit-frame-pointer
asan: clean $(TARGET)

clean:
	$(RM) $(TARGET)
