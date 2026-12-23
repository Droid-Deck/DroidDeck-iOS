// SPDX-License-Identifier: GPL-3.0-only
// Link this file with app/DeckPad.m. No Steam Input provider is registered.
#import "../app/Controls.m"
typedef struct Device Device;
extern Device *SDL_hid_open_path(const char *);
extern int SDL_hid_read_timeout(Device *,uint8_t *,size_t,int);
extern int SDL_hid_close(Device *);
static unsigned compositions, pages;
void cef_host_compose(int state) { compositions++; }
void gamescope_start(UIWindow *w) {}
void gamescope_compose(bool game, int state) {}
void steam_page_run(const char *script) { pages++; }
static void show(int state) { controls_game(show,state); }
static void sendPad(uint32_t bits) { on_screen=(Pad){.low=bits}; publish(); }

static bool received(Device *dev,uint32_t expected) {
    uint8_t b[64]={0};
    if (SDL_hid_read_timeout(dev,b,sizeof b,0)!=64 || b[0]!=1 || b[2]!=9 || b[3]!=64) return false;
    uint32_t buttons;
    memcpy(&buttons,b+8,sizeof buttons);
    return buttons==expected;
}
int main(void) { @autoreleasepool {
    Device *dev=SDL_hid_open_path("deck");
    if (!dev) return 2;
    unsigned returns=0,fresh=0,menu=0,next=0,neutral=0;
    for (int i=0;i<10;i++) {
        show(0);
        sendPad(PAD_A); // The HID consumer does not poll until after the return.
        controls_game(NULL,3);
        returns+=received(dev,0);
        sendPad(PAD_B);
        fresh+=received(dev,PAD_B);
        show(0);
        Pad live={0};
        pad_read(&live);
        next+=!live.low;
        sendPad(0);
        sendPad(PAD_STEAM|PAD_A);
        controls_composition(2);
        menu+=received(dev,PAD_STEAM);
        sendPad(0);
        neutral+=received(dev,0);
        controls_game(NULL,3);
    }
    SDL_hid_close(dev);
    printf("cycles=10 returns=%u fresh=%u menu=%u next=%u released=%u\n",returns,fresh,menu,next,neutral);
    return returns!=10 || fresh!=10 || menu!=10 || next!=10 || neutral!=10 || compositions!=50 || pages;
}}
