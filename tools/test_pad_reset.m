// SPDX-License-Identifier: GPL-3.0-only
// Exercise the production window teardown and pointer path using in-memory input sinks.
#import "../wine/GameWindow.m"
#if !TARGET_OS_SIMULATOR
#error Simulator only
#endif
@implementation GameLayer
@end
GamescopeWants gamescope_wants;
NSString * const MadeiraDisplayModeChangedNotification = @"Test";
void gamescope_output(int w, int h) {}
void gamescope_vblank(double at, int hz) {}
static Pad input;
static int rx, presses, releases, detached, stopped, unbound;
__attribute__((used, visibility("default"))) unsigned pad_read(Pad *p) { *p = input; return 1; }
void winios_gamepad_set_state(int i, const struct winios_gamepad *p) {
    if (!p) detached++;
    else if (!i) rx = p->rx;
}
void winios_gamepad_set_vibration(int i, uint16_t l, uint16_t r) { if (!l && !r) stopped++; }
uint32_t winios_gamepad_get_vibration(int i, struct winios_gamepad_vibration *v) { return 0; }
void winios_pointer(int x, int y, unsigned flags, unsigned data) {
    presses += !!(flags & 2);
    releases += !!(flags & 4);
}
void madeira_display_set_layer(CAMetalLayer *l) { if (!l) unbound++; }
void winios_direct_cursor_show(int on) {}
int winios_compositor_set_hidden(int hidden) { return 1; }
void winios_set_compositor_frame(double a,double b,double c,double d) {}
void winios_set_desktop_rect(double a,double b,double c,double d,int set) {}
void winios_screen_size(int *w,int *h) {}
int winios_game_client_rect(int *x,int *y,int *w,int *h) { return 0; }
void winios_post_touch_down(int x,int y) {}
void winios_post_touch_up(int x,int y) {}
void winios_post_touch_move(int x,int y) {}
void winios_direct_cursor_get(struct winios_direct_cursor_state *s) {}
unsigned winios_direct_cursor_copy_image(void *d,size_t c,struct winios_direct_cursor_state *s) { return 0; }

int main(void) { @autoreleasepool {
    running = true;
    input.low = PAD_RIGHT_TOUCH;
    input.right_x = 200; read_pad();
    input.right_x = 230; read_pad();
    if (rx != 180) { printf("initial motion=%d\n",rx); return 2; }
    game_window_compose(2); game_window_compose(0);
    input.right_x = -100; read_pad();
    int afterMenu = rx;
    game_mouse(0,0,0,1);
    game_window_hide();
    game_mouse(0,0,0,0);
    if (running || presses != 1 || releases || detached != PADS || stopped != PADS || unbound != 1) return 3;
    running = true;
    input.right_x = 1000; read_pad();
    int afterClose = rx;
    game_mouse(0,0,0,1);
    game_mouse(0,0,0,0);
    input.right_x += 30; read_pad();
    printf("menu=%d next=%d motion=%d presses=%d releases=%d detached=%d stopped=%d layer=%d\n",
           afterMenu,afterClose,rx,presses,releases,detached,stopped,unbound);
    return afterMenu || afterClose || rx != 180 || presses != 2 || releases != 1;
}}
