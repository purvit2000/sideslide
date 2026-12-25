LABEL  = com.sideslide.agent
DIR    = $(HOME)/Library/Application Support/SideSlide
PLIST  = $(HOME)/Library/LaunchAgents/$(LABEL).plist
CFLAGS = -fobjc-arc -Os -flto -Wall -Wextra -Wno-unused-parameter
LIBS   = -F/System/Library/PrivateFrameworks -framework Cocoa -framework Carbon -framework CoreAudio \
         -framework MultitouchSupport -framework DisplayServices

sideslide: main.m Makefile
	clang $(CFLAGS) -Wl,-dead_strip main.m -o $@ $(LIBS)

build/test: test.c main.m
	mkdir -p build
	clang -Wall -fsanitize=address,undefined test.c -o $@ -framework CoreFoundation

test: build/test
	./build/test

# Start now and at every login.
install: sideslide
	-launchctl bootout gui/$$(id -u)/$(LABEL) 2>/dev/null
	mkdir -p "$(DIR)" "$(HOME)/Library/LaunchAgents"
	install -m 755 sideslide "$(DIR)/sideslide"
	sed "s|@BIN@|$(DIR)/sideslide|" $(LABEL).plist > "$(PLIST)"
	-launchctl enable gui/$$(id -u)/$(LABEL)
	launchctl bootstrap gui/$$(id -u) "$(PLIST)"

# Stop now and stay off at login. Leaves the files in place.
stop:
	launchctl disable gui/$$(id -u)/$(LABEL)
	launchctl bootout gui/$$(id -u)/$(LABEL)

.PHONY: test install stop
