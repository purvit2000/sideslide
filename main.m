// SideSlide: hold Command and slide one finger up or down the trackpad.
//   left side  -> display brightness
//   right side -> output volume
//
// Idle cost is zero by design: no timers and no polling. The process sleeps
// until a modifier key changes, and the trackpad is only read while Command is
// down. It never sees typed keys.
//
// With Accessibility permission, levels are changed by sending the keyboard's own
// brightness and volume keys, which makes macOS show its standard sliders (Control
// Center refuses direct requests from non-Apple apps). Without it, levels are set
// directly and no slider appears.
#ifndef TESTING
#import <Cocoa/Cocoa.h>
#include <IOKit/hidsystem/ev_keymap.h>
#endif
#include <Carbon/Carbon.h>
#include <AudioToolbox/AudioToolbox.h>
#include <CoreAudio/CoreAudio.h>
#include <math.h>
#include <pthread.h>
#include <pthread/introspection.h>
#include <stdatomic.h>
#include <stdbool.h>

// ---- Tuning -----------------------------------------------------------------
#define SIDE_WIDTH    0.33f  // share of the pad's width that counts as each side
#define FULL_RANGE_MM 70.0f  // finger travel that takes a level from 0 to 100%
#define START_MM      2.5f   // travel before a slide starts (ignores resting fingers)
#define STEP          0.004f // smallest level change worth applying

// ---- Private system frameworks (no public API exists for these) ---------------
typedef struct {
    int32_t frame; double time;
    int32_t id, state, unused[2];
    float x, y;              // 0...1, origin at the bottom left
    float rest[14];
} Touch;
_Static_assert(sizeof(Touch) == 96, "Touch must match MultitouchSupport's layout");
enum { TOUCH_MAKE = 3, TOUCH_DOWN = 4 };

typedef const void *MTDeviceRef;
typedef int (*MTCallback)(MTDeviceRef, Touch *, int, double, int);
extern CFArrayRef MTDeviceCreateList(void);
extern void MTRegisterContactFrameCallback(MTDeviceRef, MTCallback);
extern void MTUnregisterContactFrameCallback(MTDeviceRef, MTCallback);
extern int  MTDeviceStart(MTDeviceRef, int);
extern int  MTDeviceStop(MTDeviceRef);
extern int  MTDeviceGetSensorSurfaceDimensions(MTDeviceRef, int *w, int *h); // 1/100 mm

extern bool DisplayServicesCanChangeBrightness(CGDirectDisplayID);
extern int  DisplayServicesGetBrightness(CGDirectDisplayID, float *);
extern int  DisplayServicesSetBrightness(CGDirectDisplayID, float);

// ---- Levels -------------------------------------------------------------------
typedef enum { BRIGHTNESS, VOLUME } Control;

// Everything that touches the system, so test.c can replace it.
static bool levelRead(Control c, float *v);
static float levelWrite(Control c, float from, float to); // returns the level reached
static void unmute(void);
static void freezePointer(bool on);
static bool commandHeld(void), buttonDown(void);

#ifndef TESTING
static uint32_t target; // display or audio device being adjusted
static bool useKeys;    // allowed to send keys, so macOS shows its sliders
#define KEY_STEPS 64    // Option+Shift makes each key press a quarter of 1/16
static const AudioObjectPropertyAddress volumeAddr = {
    kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
    kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain };

static bool levelRead(Control c, float *v) {
    useKeys = AXIsProcessTrusted();
    if (c == BRIGHTNESS) {
        CGDirectDisplayID ids[8]; uint32_t n = 0; // main display comes first
        CGGetActiveDisplayList(8, ids, &n);
        for (uint32_t i = 0; i < n; i++)
            if (DisplayServicesCanChangeBrightness(ids[i])) {
                target = ids[i];
                return DisplayServicesGetBrightness(target, v) == 0;
            }
        return false;
    }
    AudioObjectPropertyAddress a = { kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    UInt32 size = sizeof target;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, &target)) return false;
    size = sizeof *v;
    return AudioObjectGetPropertyData(target, &volumeAddr, 0, NULL, &size, v) == 0;
}

static void pressKey(int key) {
    @autoreleasepool {
        // Flags are explicit so that the held Command key is not part of the press.
        NSEventModifierFlags flags = NSEventModifierFlagOption | NSEventModifierFlagShift;
        for (int state = NX_KEYDOWN; state <= NX_KEYUP; state++) {
            NSEvent *e = [NSEvent otherEventWithType:NSEventTypeSystemDefined location:NSZeroPoint
                modifierFlags:flags timestamp:0 windowNumber:0 context:nil
                subtype:NX_SUBTYPE_AUX_CONTROL_BUTTONS data1:key << 16 | state << 8 data2:-1];
            CGEventSetFlags(e.CGEvent, (CGEventFlags)flags);
            CGEventPost(kCGHIDEventTap, e.CGEvent);
        }
    }
}

static float levelWrite(Control c, float from, float to) {
    if (useKeys) {
        bool up = to > from, atEnd = to == 0 || to == 1;
        float exact = fabsf(to - from) * KEY_STEPS;
        int presses = atEnd ? ceilf(exact) : floorf(exact);
        int key = c == BRIGHTNESS ? (up ? NX_KEYTYPE_BRIGHTNESS_UP : NX_KEYTYPE_BRIGHTNESS_DOWN)
                                  : (up ? NX_KEYTYPE_SOUND_UP : NX_KEYTYPE_SOUND_DOWN);
        for (int i = 0; i < presses; i++) pressKey(key);
        return atEnd ? to : from + (up ? presses : -presses) / (float)KEY_STEPS;
    }
    if (c == BRIGHTNESS) DisplayServicesSetBrightness(target, to);
    else AudioObjectSetPropertyData(target, &volumeAddr, 0, NULL, sizeof to, &to);
    return to;
}

static void unmute(void) {
    AudioObjectPropertyAddress a = { kAudioDevicePropertyMute,
        kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain };
    UInt32 off = 0;
    AudioObjectSetPropertyData(target, &a, 0, NULL, sizeof off, &off);
}

static void freezePointer(bool on) { CGAssociateMouseAndMouseCursorPosition(!on); }
static bool commandHeld(void) {
    return CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState) & kCGEventFlagMaskCommand;
}
static bool buttonDown(void) {
    return CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonLeft);
}
#endif

// ---- Gesture (runs on the trackpad's thread, only while Command is down) --------
static atomic_bool listening;
static void setListening(bool on);
static void stopListening(void *unused) { setListening(false); }

static struct {
    enum { IDLE, PENDING, SLIDING, REJECTED } phase;
    MTDeviceRef device;
    int32_t id;
    Control control;
    float x0, y0, lastY, level, applied;
    unsigned frames;
} g;

static void endGesture(void) {
    if (g.phase == SLIDING) freezePointer(false);
    g.phase = IDLE;
}

static int onFrame(MTDeviceRef dev, Touch *t, int n, double time, int frame) {
    if (!atomic_load(&listening)) return 0;
    if (g.phase != IDLE && g.device != dev) return 0; // another trackpad is in use

    // Safety net in case the key-up was never delivered (sleep, login window...).
    if (++g.frames % 32 == 0 && !commandHeld()) {
        dispatch_async_f(dispatch_get_main_queue(), NULL, stopListening);
        return 0;
    }

    int down = 0; Touch *finger = NULL;
    for (int i = 0; i < n; i++) {
        if (t[i].state != TOUCH_MAKE && t[i].state != TOUCH_DOWN) continue;
        down++;
        if (g.phase == IDLE || t[i].id == g.id) finger = &t[i];
    }
    if (down == 0) { endGesture(); return 0; }
    if (g.phase == REJECTED) return 0;
    if (g.phase == SLIDING && !finger) { endGesture(); g.phase = REJECTED; g.device = dev; return 0; }
    // Two or more fingers is a scroll or zoom, not ours.
    if (g.phase != SLIDING && (down > 1 || !finger)) { g.phase = REJECTED; g.device = dev; return 0; }

    if (g.phase == IDLE) {
        g.device = dev; g.id = finger->id;
        g.x0 = finger->x; g.y0 = finger->y;
        g.control = finger->x < 0.5f ? BRIGHTNESS : VOLUME;
        bool side = finger->x <= SIDE_WIDTH || finger->x >= 1 - SIDE_WIDTH;
        g.phase = side ? PENDING : REJECTED;
        return 0;
    }

    int w = 0, h = 0;
    MTDeviceGetSensorSurfaceDimensions(dev, &w, &h);
    if (g.phase == PENDING) {
        float dx = fabsf(finger->x - g.x0) * w / 100, dy = fabsf(finger->y - g.y0) * h / 100;
        if (dx < START_MM && dy < START_MM) return 0;
        // Sideways movement or a drag is ordinary pointer use.
        if (dy < dx * 1.5f || buttonDown() || !levelRead(g.control, &g.level)) {
            g.phase = REJECTED; return 0;
        }
        g.applied = g.level; g.lastY = finger->y;
        g.phase = SLIDING;
        freezePointer(true);
        if (!atomic_load(&listening)) { freezePointer(false); return 0; } // released just now
        if (g.control == VOLUME && finger->y > g.y0) unmute();
        return 0;
    }

    g.level += (finger->y - g.lastY) * h / 100 / FULL_RANGE_MM;
    g.level = fminf(1, fmaxf(0, g.level));
    g.lastY = finger->y;
    bool atEnd = g.level == 0 || g.level == 1;
    if (g.level != g.applied && (atEnd || fabsf(g.level - g.applied) >= STEP))
        g.applied = levelWrite(g.control, g.applied, g.level);
    return 0;
}

// ---- Command key ----------------------------------------------------------------
#ifndef TESTING
static CFArrayRef devices;

// MTDeviceStart creates a thread that MTDeviceStop ends but never joins, which
// leaks its stack on every Command press. Catch the thread as it is created and
// detach it, so the system frees it on exit.
static pthread_introspection_hook_t previousHook;
static bool starting;
static pthread_t started;

static void onThread(unsigned event, pthread_t thread, void *addr, size_t size) {
    if (event == PTHREAD_INTROSPECTION_THREAD_CREATE && pthread_main_np() && starting) started = thread;
    if (previousHook) previousHook(event, thread, addr, size);
}

static void startDevice(MTDeviceRef d) {
    started = NULL; starting = true;
    MTDeviceStart(d, 0);
    starting = false;
    if (started) pthread_detach(started);
}

static void setListening(bool on) {
    if (on == atomic_load(&listening)) return;
    if (on) {
        // Listed on each press (under 1 ms) so that trackpads can come and go.
        if (!(devices = MTDeviceCreateList())) return;
        g.phase = IDLE; g.frames = 0;
        atomic_store(&listening, true);
    } else {
        atomic_store(&listening, false);
    }
    for (CFIndex i = 0; i < CFArrayGetCount(devices); i++) {
        MTDeviceRef d = CFArrayGetValueAtIndex(devices, i);
        int w = 0, h = 0;
        MTDeviceGetSensorSurfaceDimensions(d, &w, &h);
        if (w <= h) continue; // a Magic Mouse is taller than it is wide
        if (on) { MTRegisterContactFrameCallback(d, onFrame); startDevice(d); }
        else    { MTUnregisterContactFrameCallback(d, onFrame); MTDeviceStop(d); }
    }
    if (!on) {
        CFRelease(devices); devices = NULL;
        g.phase = IDLE;
        freezePointer(false); // unconditional, so the pointer can never stay stuck
    }
}

static OSStatus onModifiers(EventHandlerCallRef next, EventRef e, void *ctx) {
    UInt32 m = 0;
    GetEventParameter(e, kEventParamKeyModifiers, typeUInt32, NULL, sizeof m, NULL, &m);
    // Command alone; Cmd+Shift and friends are left to other shortcuts.
    setListening((m & (cmdKey | shiftKey | optionKey | controlKey)) == cmdKey);
    return eventNotHandledErr;
}

int main(void) {
    EventTypeSpec spec = { kEventClassKeyboard, kEventRawKeyModifiersChanged };
    if (InstallEventHandler(GetEventMonitorTarget(), onModifiers, 1, &spec, NULL, NULL)) return 1;
    previousHook = pthread_introspection_hook_install(onThread);
    // Asks once; the permission takes effect without a restart.
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{ (__bridge id)kAXTrustedCheckOptionPrompt: @YES });
    EventRef e;
    while (ReceiveNextEvent(0, NULL, kEventDurationForever, true, &e) == noErr) {
        SendEventToEventTarget(e, GetEventDispatcherTarget());
        ReleaseEvent(e);
    }
    return 0;
}
#endif
