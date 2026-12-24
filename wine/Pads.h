// The app's own controller: the controls on the screen (Controls.m). Steam sees it as a Steam Deck's built-in controller (DeckPad.m).
// Windows games have the controllers that Steam makes of this one and of real ones (SteamInput.m, wine/GameWindow.m).
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint32_t low, high;                          // buttons, numbered as in the Deck's reports
    int16_t lx, ly, rx, ry;                      // sticks, up is positive
    int16_t left_x, left_y, right_x, right_y;    // trackpads
    uint16_t lt, rt;                             // triggers, 0 to 32767
} Pad;

enum {
    PAD_R2 = 1 << 0, PAD_L2 = 1 << 1, PAD_R1 = 1 << 2, PAD_L1 = 1 << 3, PAD_Y = 1 << 4, PAD_B = 1 << 5, PAD_X = 1 << 6, PAD_A = 1 << 7,
    PAD_UP = 1 << 8, PAD_RIGHT = 1 << 9, PAD_LEFT = 1 << 10, PAD_DOWN = 1 << 11, PAD_VIEW = 1 << 12, PAD_STEAM = 1 << 13, PAD_MENU = 1 << 14,
    PAD_L5 = 1 << 15, PAD_R5 = 1 << 16, PAD_LEFT_CLICK = 1 << 17, PAD_RIGHT_CLICK = 1 << 18, PAD_LEFT_TOUCH = 1 << 19, PAD_RIGHT_TOUCH = 1 << 20,
    PAD_L3 = 1 << 22, PAD_R3 = 1 << 26,
};
enum { PAD_HIGH_L4 = 1 << 9, PAD_HIGH_R4 = 1 << 10, PAD_HIGH_QUICK = 1 << 18 };

unsigned pad_read(Pad *now);                     // with a real controller's; returns a number that is another one after every change
unsigned pad_read_steam(Pad *now);               // the same for Steam: nothing while a game is in front
unsigned pad_wait(unsigned seen, int ms);        // waits for a change, at most this long
void pad_rumble(int number, uint16_t strong, uint16_t weak);  // the player's place, -1 for the Deck's own controls
