// SDL's HID functions, through which Steam reads Valve's own controllers. They have one device: the controller of a Steam Deck, as in DroidDeck.
#import <Foundation/Foundation.h>
#include <wchar.h>
#include "../wine/Pads.h"

#define EX __attribute__((visibility("default")))
enum { REPORT = 64, ATTRIBUTES = 0x83, TEXT = 0xAE, CHIP = 0xBA, RUMBLE = 0xEB };
static const char SERIAL[] = "DROIDDECK0001";

typedef struct Info {
    char *path;
    uint16_t vendor, product;
    wchar_t *serial;
    uint16_t release;
    wchar_t *maker, *name;
    uint16_t usage_page, usage;
    int interface, interface_class, interface_subclass, interface_protocol, bus;
    struct Info *next;
} Info;
typedef struct { unsigned seen; uint32_t packet; double sent; bool no_wait; uint8_t asked; } Device;

EX int SDL_hid_init(void) { return 0; }
EX int SDL_hid_exit(void) { return 0; }
EX uint32_t SDL_hid_device_change_count(void) { return 1; }
EX void SDL_hid_free_enumeration(Info *i) { free(i); }
EX Info *SDL_hid_enumerate(uint16_t vendor, uint16_t product) {
    if ((vendor && vendor != 0x28DE) || (product && product != 0x1205)) return NULL;
    Info *i = calloc(1, sizeof *i);
    *i = (Info){"deck", 0x28DE, 0x1205, L"DROIDDECK0001", 0x100, L"Valve Software", L"Steam Deck Controller", 0xFF00, 1, 2, 3, 0, 0, 1, NULL};  // a Mac client opens it only with these usages (0xFF00, 1)
    return i;
}
EX Device *SDL_hid_open_path(const char *path) { return path && !strcmp(path, "deck") ? calloc(1, sizeof(Device)) : NULL; }
EX Device *SDL_hid_open(uint16_t vendor, uint16_t product, const wchar_t *serial) { return vendor == 0x28DE && product == 0x1205 ? calloc(1, sizeof(Device)) : NULL; }
EX int SDL_hid_close(Device *d) { free(d); return 0; }
EX int SDL_hid_set_nonblocking(Device *d, int on) { d->no_wait = on; return 0; }
static int text(wchar_t *to, size_t n, const wchar_t *from) { wcslcpy(to, from, n); return 0; }
EX int SDL_hid_get_manufacturer_string(Device *d, wchar_t *to, size_t n) { return text(to, n, L"Valve Software"); }
EX int SDL_hid_get_product_string(Device *d, wchar_t *to, size_t n) { return text(to, n, L"Steam Deck Controller"); }
EX int SDL_hid_get_serial_number_string(Device *d, wchar_t *to, size_t n) { return text(to, n, L"DROIDDECK0001"); }

static void put16(uint8_t *p, int v) { p[0] = v; p[1] = v >> 8; }
static void put32(uint8_t *p, uint32_t v) { put16(p, v); put16(p + 2, v >> 16); }
static void report(uint8_t *r, uint32_t packet, const Pad *p) {
    memset(r, 0, REPORT);
    r[0] = 1; r[2] = 9; r[3] = REPORT;
    put32(r + 4, packet); put32(r + 8, p->low); put32(r + 12, p->high);
    put16(r + 16, p->left_x); put16(r + 18, p->left_y); put16(r + 20, p->right_x); put16(r + 22, p->right_y);
    put16(r + 28, 16384);  // lying still: one g downwards
    put16(r + 44, p->lt); put16(r + 46, p->rt);
    put16(r + 48, p->lx); put16(r + 50, p->ly); put16(r + 52, p->rx); put16(r + 54, p->ry);
}
// A Deck reports all the time. Here that is 125 times a second while something is held or moving and 4 times when nothing happens.
EX int SDL_hid_read_timeout(Device *d, uint8_t *to, size_t n, int ms) {
    Pad now;
    double end = CFAbsoluteTimeGetCurrent() + (ms < 0 ? 1e9 : ms / 1000.);
    for (;;) {
        unsigned change = pad_read_steam(&now);
        static const Pad still;
        double at = CFAbsoluteTimeGetCurrent(), due = d->sent + (memcmp(&now, &still, sizeof now) ? .008 : .25);
        if (change != d->seen || at >= due) {
            uint8_t r[REPORT];
            d->seen = change; d->sent = at;
            report(r, ++d->packet, &now);
            n = MIN(n, sizeof r);
            memcpy(to, r, n);
            return (int)n;
        }
        if (at >= end) return 0;
        pad_wait(change, MAX(1, (int)((MIN(due, end) - at) * 1000)));
    }
}
EX int SDL_hid_read(Device *d, uint8_t *to, size_t n) { return SDL_hid_read_timeout(d, to, n, d->no_wait ? 0 : -1); }
EX int SDL_hid_write(Device *d, const uint8_t *from, size_t n) { return (int)n; }
EX int SDL_hid_send_feature_report(Device *d, const uint8_t *from, size_t n) {
    if (n < 2) return -1;
    d->asked = from[1];
    if (from[1] == RUMBLE && n >= 10) pad_rumble(-1, from[6] | from[7] << 8, from[8] | from[9] << 8);
    return (int)n;
}
EX int SDL_hid_get_feature_report(Device *d, uint8_t *to, size_t n) {
    static const uint8_t attributes[] = {0x00, 0x83, 0x2d, 0x01, 0x05, 0x12, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x0a, 0x2b,
                                         0x12, 0xa9, 0x62, 0x04, 0xad, 0xf1, 0xe4, 0x65, 0x09, 0x2e, 0x00, 0x00, 0x00, 0x0b, 0xa0,
                                         0x0f, 0x00, 0x00, 0x0d, 0x00, 0x00, 0x00, 0x00, 0x0c, 0x00, 0x00, 0x00, 0x00, 0x0e};
    uint8_t r[REPORT + 1] = {0, d->asked};
    if (d->asked == ATTRIBUTES) memcpy(r, attributes, sizeof attributes);
    if (d->asked == TEXT) { r[2] = 0x14; r[3] = 1; memcpy(r + 4, SERIAL, sizeof SERIAL - 1); }
    if (d->asked == CHIP) { r[2] = 0x11; memcpy(r + 4, "DROIDDECKCHIP01", 15); }
    n = MIN(n, sizeof r);
    memcpy(to, r, n);
    return (int)n;
}
