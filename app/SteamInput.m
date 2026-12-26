// What Steam does to a computer's input. Its Mac client has two ways, and here both lead to the game or to Steam's own page, whichever is in front:
// - Valve's driver for virtual devices (libsteaminput.dylib), through which Steam Input makes an Xbox controller, a mouse and a keyboard of the real
//   controller, as the player's layout for the game says. The client looks for it; these are its four functions.
// - The Mac's functions for made-up key presses, through which Steam's keyboard on the screen types.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <os/lock.h>
#import <sys/stat.h>
#define EX __attribute__((visibility("default")))
extern void probe_log(const char *format, ...) __attribute__((weak_import));
extern bool controls_to_game(void);                                          // Controls.m
extern void controls_swap(int place, int other);                             // Controls.m
extern void cef_host_type(int vk, const char *name, const char *text);       // CefHost.m
extern void *windows_function(const char *name);                             // Games.m
#define GAME(name) ((typeof(name) *)windows_function(#name))                 // wine/GameWindow.m
extern void game_key(int vk, bool down), game_text(unsigned c, int vk, bool shift), game_mouse(int x, int y, int wheel, unsigned buttons), game_pad(int number);

// Windows' numbers for the keys of a USB keyboard, from 0x04 on, and for its eight modifiers
static const uint8_t KEYS[] = {
    'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z',
    '1', '2', '3', '4', '5', '6', '7', '8', '9', '0', 0x0D, 0x1B, 0x08, 0x09, 0x20, 0xBD, 0xBB, 0xDB, 0xDD, 0xDC, 0xDC, 0xBA, 0xDE, 0xC0, 0xBC, 0xBE, 0xBF, 0x14,
    0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x7B, 0x2C, 0x91, 0x13, 0x2D, 0x24, 0x21, 0x2E, 0x23, 0x22, 0x27, 0x25, 0x28, 0x26,
    0x90, 0x6F, 0x6A, 0x6D, 0x6B, 0x0D, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x60, 0x6E, 0xE2, 0x5D};
static const uint8_t MODIFIERS[] = {0xA2, 0xA0, 0xA4, 0x5B, 0xA3, 0xA1, 0xA5, 0x5C};

static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
enum { PADS = 4 };
static uint8_t mouse_buttons;
static bool used, pad[PADS];        // Steam has made a device; and these controllers
static uint8_t pad_now[PADS][20], keys_now[8];

// Steam's controllers are GamePad-1 to GamePad-4: 0 to 3 here, and -1 for another device.
static int pad_number(const char *name) {
    int n = strncmp(name, "GamePad-", 8) ? 0 : atoi(name + 8);
    return n <= PADS ? n - 1 : -1;
}
// Steam's menu can change the order of the players. Its Mac client then makes and removes a controller by the name of its place, but goes on sending by the
// name of the number it gave the controller at first, the lowest free one. So everything here has that number, and the place is where Steam writes it for SDL
// and Proton: in the file that games know as SteamVirtualGamepadInfo.
static int place[PADS];
static uint64_t handle[PADS], own;  // own: of the controls on the screen, a Steam Deck's
static struct timespec written;     // the file, when it was last read
static bool follow_order(void) {  // with the lock; whether the order has changed
    static uint64_t looked;
    static char *file;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (now - looked < 20000000) return false;
    looked = now;
    if (!file) file = strdup([NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"home/Library/Application Support/Steam/config/virtualgamepadinfo.txt"].fileSystemRepresentation);
    struct stat is;
    if (stat(file, &is) || !memcmp(&is.st_mtimespec, &written, sizeof written)) return false;
    FILE *f = fopen(file, "r");
    if (!f) return false;
    written = is.st_mtimespec;
    uint64_t at[PADS] = {0};
    char line[256];
    unsigned maker = 0, product = 0;
    for (int slot = -1; fgets(line, sizeof line, f);) {
        if (sscanf(line, "[slot %d]", &slot) == 1 || sscanf(line, "VID=%x", &maker) == 1 || sscanf(line, "PID=%x", &product) == 1) continue;
        if (slot >= 0 && slot < PADS && sscanf(line, "handle=%llx", &at[slot]) == 1 && maker == 0x28de && product == 0x1205) own = at[slot];
    }
    fclose(f);
    bool changed = false;
    for (int i = 0; i < PADS; i++) {
        if (!pad[i]) continue;
        bool there = false;
        for (int slot = 0; slot < PADS; slot++) there |= at[slot] == handle[i];
        if (!there) handle[i] = 0;
        for (int k = 0; !handle[i] && k <= PADS; k++) {  // a new one: what is written at its place, or else at the first that no other has
            uint64_t new = at[k ? k - 1 : place[i]];
            for (int other = 0; other < PADS; other++) if (pad[other] && handle[other] == new) new = 0;
            handle[i] = new;
        }
        for (int slot = 0; slot < PADS; slot++) if (handle[i] && at[slot] == handle[i] && place[i] != slot) { place[i] = slot; changed = true; probe_log("steam input: GamePad-%d is player %d", i + 1, slot + 1); }
    }
    return changed;
}
static int at_place(int slot) {
    for (int i = 0; i < PADS; i++) if (pad[i] && place[i] == slot) return i;
    return -1;
}
// Many games listen to the first player only, and Steam keeps that place for a Deck's own controls until it is told otherwise in its menu. Those on the
// screen go away for a real controller, so the first of the real ones takes their place, and they get it back when it leaves. That is seen to when one comes
// or goes and when a game starts, as Steam forgets the order after each game. In between, the order that somebody chooses in the menu stays.
EX void steam_input_order(void) {
    static int asked;
    int now = ++asked;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{  // Steam has written its file by then
        if (now != asked) return;
        os_unfair_lock_lock(&lock);
        follow_order();
        int deck = -1, first = PADS;
        for (int i = 0; i < PADS; i++) {
            if (!pad[i] || !handle[i]) continue;
            if (handle[i] == own) deck = place[i];
            else first = MIN(first, place[i]);
        }
        os_unfair_lock_unlock(&lock);
        if (first == PADS ? deck > 0 : deck >= 0 && deck < first) controls_swap(deck, first == PADS ? 0 : first);
    });
}
static bool held(const uint8_t *keys, uint8_t key) { return memchr(keys + 2, key, 6) != NULL; }
static void keyboard(const uint8_t *now) {
    uint8_t was[8];
    os_unfair_lock_lock(&lock);
    memcpy(was, keys_now, 8); memcpy(keys_now, now, 8);
    os_unfair_lock_unlock(&lock);
    typeof(game_key) *key = GAME(game_key);
    if (!key) return;
    for (int i = 0; i < 8; i++) if ((was[0] ^ now[0]) >> i & 1) key(MODIFIERS[i], now[0] >> i & 1);
    for (int i = 2; i < 8; i++) {
        if (was[i] >= 4 && was[i] - 4u < sizeof KEYS && !held(now, was[i])) key(KEYS[was[i] - 4], false);
        if (now[i] >= 4 && now[i] - 4u < sizeof KEYS && !held(was, now[i])) key(KEYS[now[i] - 4], true);
    }
}
// Remember only buttons sent to the game. While Steam has focus, allow
// releases through without forwarding motion, scroll or new presses.
static void pointer_report(const uint8_t *report, bool focused) {
    typeof(game_mouse) *mouse = GAME(game_mouse);
    os_unfair_lock_lock(&lock);
    uint8_t was = mouse_buttons;
    uint8_t now = focused ? report[0] : (was & report[0]);
    mouse_buttons = mouse ? now : 0;
    os_unfair_lock_unlock(&lock);
    if (!mouse) return;
    if (focused) mouse((int8_t)report[1], (int8_t)report[2], (int8_t)report[3], now);
    else if (was != now) mouse(0, 0, 0, now);
}
EX bool SteamInput_Available(void) { return true; }
EX bool SteamInput_Create(const char *name, const char *maker, const char *serial, uint32_t vendor, uint32_t product, uint32_t kind, const uint8_t *description, uint32_t size) {
    probe_log("steam input: %s", name);
    os_unfair_lock_lock(&lock);
    used = true;
    int n = pad_number(name);
    if (n >= 0) {
        int i = 0;
        while (i < PADS - 1 && pad[i]) i++;
        pad[i] = true; place[i] = n; handle[i] = 0;
        written = (struct timespec){0};
        memset(pad_now[i], 0, sizeof pad_now[i]);
    }
    os_unfair_lock_unlock(&lock);
    if (n >= 0) dispatch_async(dispatch_get_main_queue(), ^{ steam_input_order(); });
    return true;
}
EX bool SteamInput_Send(const char *name, const uint8_t *report, uint32_t size) {
    int n = pad_number(name);
    if (n >= 0 && size == sizeof pad_now[n]) {
        os_unfair_lock_lock(&lock);
        memcpy(pad_now[n], report, size);
        // Up is negative in the reports Steam makes for a Mac, and positive for Windows. ~ also turns the lowest value into the highest.
        for (int at = 8; at <= 12; at += 4) { int16_t y; memcpy(&y, pad_now[n] + at, 2); y = ~y; memcpy(pad_now[n] + at, &y, 2); }
        bool all = follow_order();
        int slot = place[n];
        os_unfair_lock_unlock(&lock);
        typeof(game_pad) *now = GAME(game_pad);
        for (int i = 0; now && i < PADS; i++) if (all || i == slot) now(i);
    } else if (!strcmp(name, "Mouse-1") && size == 4) {
        pointer_report(report, controls_to_game());
    } else if (!strcmp(name, "Keyboard-1") && size == 8 && (controls_to_game() || !memcmp(report, (uint8_t[8]){0}, 8))) keyboard(report);
    return true;
}
EX void SteamInput_Destroy(const char *name) {
    probe_log("steam input: %s gone", name);
    // A layout can disappear without sending a final neutral report.
    if (!strcmp(name, "Keyboard-1")) keyboard((const uint8_t[8]){0});
    if (!strcmp(name, "Mouse-1")) pointer_report((const uint8_t[4]){0}, false);
    os_unfair_lock_lock(&lock);
    int n = pad_number(name);
    follow_order();
    if (n >= 0 && (n = at_place(n)) >= 0) pad[n] = false;
    os_unfair_lock_unlock(&lock);
    if (n >= 0) dispatch_async(dispatch_get_main_queue(), ^{ steam_input_order(); });
}
// Who the player in this place is: the number Steam gave the controller at first, which the controller itself has too, or -1 for the controls on the screen
EX int steam_input_number(int slot) {
    os_unfair_lock_lock(&lock);
    follow_order();
    int n = slot < 0 ? -1 : used ? at_place(slot) : slot;
    if (used && n >= 0 && handle[n] && handle[n] == own) n = -1;
    os_unfair_lock_unlock(&lock);
    return n;
}
// For the game's XInput: 1 with the last report of Steam's controller, 0 when the game's layout has none but keys and a mouse, -1 without Steam Input.
EX int steam_input_pad(int number, uint8_t *report) {
    os_unfair_lock_lock(&lock);
    follow_order();
    int n = at_place(number);
    if (n >= 0 && controls_to_game()) memcpy(report, pad_now[n], sizeof pad_now[n]);
    else memset(report, 0, sizeof pad_now[0]);  // also when a menu is open over the game
    int is = used ? n >= 0 : -1;
    os_unfair_lock_unlock(&lock);
    return is;
}

// Key presses, one event for every press; Steam sends none for letting go.
@interface KeyPress : NSObject { @public uint16_t key; bool down; NSString *text; }
@end
@implementation KeyPress
@end
EX CFTypeRef CGEventCreateKeyboardEvent(void *source, uint16_t key, bool down) {
    KeyPress *k = [KeyPress new];
    k->key = key; k->down = down;
    return CFBridgingRetain(k);
}
EX void CGEventKeyboardSetUnicodeString(CFTypeRef e, unsigned long length, const uint16_t *text) {
    if (e && [(__bridge id)e isKindOfClass:KeyPress.class]) ((__bridge KeyPress *)e)->text = [NSString stringWithCharacters:text length:length];
}
static void type_text(NSString *text) {
    static const char plain[] = "`1234567890-=[]\\;',./ ", shifted[] = "~!@#$%^&*()_+{}|:\"<>?";
    static const uint8_t vk[] = {0xC0, '1', '2', '3', '4', '5', '6', '7', '8', '9', '0', 0xBD, 0xBB, 0xDB, 0xDD, 0xDC, 0xBA, 0xDE, 0xBC, 0xBE, 0xBF, 0x20};
    if (!controls_to_game()) { cef_host_type(0, NULL, text.UTF8String); return; }
    typeof(game_text) *type = GAME(game_text);
    for (NSUInteger i = 0; type && i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        const char *a = c && c < 128 ? strchr(plain, c) : NULL, *b = c && c < 128 ? strchr(shifted, c) : NULL;
        bool small = c >= 'a' && c <= 'z', big = c >= 'A' && c <= 'Z';
        type(c, small ? c - 32 : big ? c : a ? vk[a - plain] : b ? vk[b - shifted] : 0, big || b);
    }
}
EX void CGEventPost(uint32_t where, CFTypeRef e) {
    static const struct { uint16_t mac; int vk; const char *name; } special[] = {
        {0x24, 0x0D, "Enter"}, {0x33, 0x08, "Backspace"}, {0x7B, 0x25, "ArrowLeft"}, {0x7C, 0x27, "ArrowRight"}, {0x7D, 0x28, "ArrowDown"}, {0x7E, 0x26, "ArrowUp"}};
    if (!e || ![(__bridge id)e isKindOfClass:KeyPress.class]) return;
    KeyPress *k = (__bridge KeyPress *)e;
    if (!k->down) return;
    if (k->text) { type_text(k->text); return; }
    for (size_t i = 0; i < sizeof special / sizeof *special; i++) {
        if (special[i].mac != k->key) continue;
        typeof(game_key) *key = GAME(game_key);
        if (!controls_to_game()) cef_host_type(special[i].vk, special[i].name, NULL);
        else if (key) { key(special[i].vk, true); key(special[i].vk, false); }
    }
}

// A keyboard that is connected to the iPhone or iPad, key by key in USB's numbers. A game gets the keys themselves; Steam's pages get what they would type
// on a US keyboard.
static void type_key(unsigned usage, int vk, bool shift, bool caps) {
    static const char plain[] = "abcdefghijklmnopqrstuvwxyz1234567890", shifted[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZ!@#$%^&*()";
    static const char marks[] = " -=[]\\\\;'`,./", shifted_marks[] = " _+{}||:\"~<>?";  // from the space bar (0x2C) on
    static const struct { unsigned usage; int vk; const char *name; } named[] = {
        {0x28, 0x0D, "Enter"}, {0x58, 0x0D, "Enter"}, {0x29, 0x1B, "Escape"}, {0x2A, 0x08, "Backspace"}, {0x2B, 0x09, "Tab"}, {0x4A, 0x24, "Home"},
        {0x4B, 0x21, "PageUp"}, {0x4C, 0x2E, "Delete"}, {0x4D, 0x23, "End"}, {0x4E, 0x22, "PageDown"}, {0x4F, 0x27, "ArrowRight"},
        {0x50, 0x25, "ArrowLeft"}, {0x51, 0x28, "ArrowDown"}, {0x52, 0x26, "ArrowUp"}};
    for (size_t i = 0; i < sizeof named / sizeof *named; i++)
        if (named[i].usage == usage) { cef_host_type(named[i].vk, named[i].name, NULL); return; }
    char text[2] = {0};
    if (usage >= 0x04 && usage <= 0x27) text[0] = (usage < 0x1E && caps != shift) || (usage >= 0x1E && shift) ? shifted[usage - 0x04] : plain[usage - 0x04];
    else if (usage >= 0x2C && usage <= 0x38) text[0] = (shift ? shifted_marks : marks)[usage - 0x2C];
    if (text[0]) cef_host_type(0, NULL, text);
}
EX void hardware_key(unsigned usage, bool down) {  // main thread
    static bool in_game[256], shift[2], caps;
    int vk = usage >= 4 && usage - 4 < sizeof KEYS ? KEYS[usage - 4] : usage >= 0xE0 && usage < 0xE8 ? MODIFIERS[usage - 0xE0] : 0;
    if (!vk) return;
    if (usage == 0xE1 || usage == 0xE5) shift[usage == 0xE5] = down;
    if (usage == 0x39 && down) caps = !caps;
    if (down ? controls_to_game() : in_game[usage]) {  // a key is let go where it was pressed
        typeof(game_key) *key = GAME(game_key);
        if (key) key(vk, down);
        in_game[usage] = down;
    } else if (down) type_key(usage, vk, shift[0] || shift[1], caps);
}
