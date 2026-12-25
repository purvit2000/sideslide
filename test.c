// Feeds synthetic finger movement to the gesture code; changes no real settings.
#define TESTING
#include "main.m"
#include <assert.h>
#include <stdio.h>

static float level[2]; static bool frozen, cmd = true, button, unmuted; static int writes;
static bool levelRead(Control c, float *v) { *v = level[c]; return true; }
static float levelWrite(Control c, float from, float to) { writes++; return level[c] = to; }
static void unmute(void) { unmuted = true; }
static void freezePointer(bool on) { frozen = on; }
static bool commandHeld(void) { return cmd; }
static bool buttonDown(void) { return button; }
static void setListening(bool on) { atomic_store(&listening, on); }
int MTDeviceGetSensorSurfaceDimensions(MTDeviceRef d, int *w, int *h) { *w = 14267; *h = 8509; return 0; }

static MTDeviceRef pad = (MTDeviceRef)1;
static void lift(void) { onFrame(pad, NULL, 0, 0, 0); assert(!frozen); }
static void slide(float x0, float y0, float x1, float y1, int fingers) {
    for (int i = 0; i <= 50; i++) {
        Touch t[2] = {0};
        for (int k = 0; k < fingers; k++) {
            t[k].id = k + 1; t[k].state = TOUCH_DOWN;
            t[k].x = x0 + (x1 - x0) * i / 50 + k * .05f; t[k].y = y0 + (y1 - y0) * i / 50;
        }
        onFrame(pad, t, fingers, 0, i);
    }
}
static void reset(void) { lift(); level[0] = level[1] = .5f; writes = 0; unmuted = button = false; }
#define UNCHANGED() assert(level[0] == .5f && level[1] == .5f && writes == 0 && !frozen)

int main(void) {
    setListening(true);
    reset(); slide(.1, .4, .1, .6, 1); assert(level[0] > .65 && level[1] == .5f && frozen); lift();
    reset(); slide(.1, .6, .1, .4, 1); assert(level[0] < .35 && level[1] == .5f);
    reset(); slide(.9, .4, .9, .6, 1); assert(level[1] > .65 && level[0] == .5f && unmuted);
    reset(); slide(.9, .6, .9, .4, 1); assert(level[1] < .35 && !unmuted);
    reset(); slide(.9, 0, .9, 1, 1); assert(level[1] == 1);
    reset(); slide(.1, 1, .1, 0, 1); assert(level[0] == 0);
    reset(); slide(.5, .2, .5, .8, 1); UNCHANGED();                 // middle
    reset(); slide(.1, .5, .9, .6, 1); UNCHANGED();                 // sideways
    reset(); slide(.1, .2, .1, .8, 2); UNCHANGED();                 // two-finger scroll
    reset(); slide(.1, .5, .1, .51, 1); UNCHANGED();                // resting finger
    reset(); button = true; slide(.1, .2, .1, .8, 1); UNCHANGED();  // drag
    reset(); setListening(false); slide(.1, .2, .1, .8, 1); UNCHANGED();  // Command up
    puts("all gesture tests passed");
}
