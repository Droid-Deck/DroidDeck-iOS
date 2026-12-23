// What Steam does to a computer's input. Its Mac client has two ways, and here both lead to the game or to Steam's own page, whichever is in front:
// - Valve's driver for virtual devices (libsteaminput.dylib), through which Steam Input makes an Xbox controller, a mouse and a keyboard of the real
//   controller, as the player's layout for the game says. The client looks for it; these are its four functions.
// - The Mac's functions for made-up key presses, through which Steam's keyboard on the screen types.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <os/lock.h>
#define EX __attribute__((visibility("default")))
extern void probe_log(const char *format, ...) __attribute__((weak_import));
extern bool controls_to_game(void);                                          // Controls.m
extern void cef_host_type(int vk, const char *name, const char *text);       // CefHost.m
extern void *windows_function(const char *name);                             // Games.m
#define GAME(name) ((typeof(name) *)windows_function(#name))                 // wine/GameWindow.m
extern void game_key(int vk, bool down), game_text(unsigned c, int vk, bool shift), game_mouse(int x, int y, int wheel, unsigned buttons);

// Windows' numbers for the keys of a USB keyboard, from 0x04 on, and for its eight modifiers
static const uint8_t KEYS[] = {
    'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z',
    '1', '2', '3', '4', '5', '6', '7', '8', '9', '0', 0x0D, 0x1B, 0x08, 0x09, 0x20, 0xBD, 0xBB, 0xDB, 0xDD, 0xDC, 0xDC, 0xBA, 0xDE, 0xC0, 0xBC, 0xBE, 0xBF, 0x14,
    0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x7B, 0x2C, 0x91, 0x13, 0x2D, 0x24, 0x21, 0x2E, 0x23, 0x22, 0x27, 0x25, 0x28, 0x26,
    0x90, 0x6F, 0x6A, 0x6D, 0x6B, 0x0D, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x60, 0x6E, 0xE2, 0x5D};
static const uint8_t MODIFIERS[] = {0xA2, 0xA0, 0xA4, 0x5B, 0xA3, 0xA1, 0xA5, 0x5C};

static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
static bool used, pad;              // Steam has made a device; and a controller
static uint8_t pad_now[20], keys_now[8];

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
EX bool SteamInput_Available(void) { return true; }
EX bool SteamInput_Create(const char *name, const char *maker, const char *serial, uint32_t vendor, uint32_t product, uint32_t kind, const uint8_t *description, uint32_t size) {
    probe_log("steam input: %s", name);
    os_unfair_lock_lock(&lock);
    used = true;
    if (!strcmp(name, "GamePad-1")) { pad = true; memset(pad_now, 0, sizeof pad_now); }
    os_unfair_lock_unlock(&lock);
    return true;
}
EX bool SteamInput_Send(const char *name, const uint8_t *report, uint32_t size) {
    if (!strcmp(name, "GamePad-1") && size == sizeof pad_now) {
        os_unfair_lock_lock(&lock);
        memcpy(pad_now, report, size);
        // Up is negative in the reports Steam makes for a Mac, and positive for Windows. ~ also turns the lowest value into the highest.
        for (int at = 8; at <= 12; at += 4) { int16_t y; memcpy(&y, pad_now + at, 2); y = ~y; memcpy(pad_now + at, &y, 2); }
        os_unfair_lock_unlock(&lock);
    } else if (!strcmp(name, "Mouse-1") && size == 4) {
        typeof(game_mouse) *mouse = GAME(game_mouse);
        if (mouse && controls_to_game()) mouse((int8_t)report[1], (int8_t)report[2], (int8_t)report[3], report[0]);
    } else if (!strcmp(name, "Keyboard-1") && size == 8 && (controls_to_game() || !memcmp(report, (uint8_t[8]){0}, 8))) keyboard(report);
    return true;
}
EX void SteamInput_Destroy(const char *name) {
    probe_log("steam input: %s gone", name);
    os_unfair_lock_lock(&lock);
    if (!strcmp(name, "GamePad-1")) pad = false;
    os_unfair_lock_unlock(&lock);
}
// For the game's XInput: 1 with the last report of Steam's controller, 0 when the game's layout has none but keys and a mouse, -1 without Steam Input.
EX int steam_input_pad(uint8_t *report) {
    os_unfair_lock_lock(&lock);
    memcpy(report, pad_now, sizeof pad_now);
    if (!controls_to_game()) memset(report, 0, sizeof pad_now);  // a menu is open over the game
    int is = used ? pad : -1;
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
