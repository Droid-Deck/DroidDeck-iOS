// SPDX-License-Identifier: GPL-3.0-only
// Exercise Steam Input device callbacks without a Steam account or Wine.
#import "../app/SteamInput.m"
#if !TARGET_OS_SIMULATOR
#error Requires iOS Simulator
#endif
static bool focus, missing;
static unsigned down, up, buttons, clicks, releases, mouse_calls, movement, wrong;
static bool pressed[256];
void controls_swap(int a, int b) {}
void probe_log(const char *fmt, ...) {}
bool controls_to_game(void) { return focus; }
void cef_host_type(int vk, const char *name, const char *text) {}
void game_key(int vk, bool on) {
    if (pressed[vk] == on) wrong++;
    pressed[vk] = on;
    if (on) down++; else up++;
}
void game_mouse(int x, int y, int wheel, unsigned now) {
    mouse_calls++;
    if (x || y || wheel) movement++;
    if (now && !buttons) clicks++;
    if (!now && buttons) releases++;
    buttons = now;
}
void *windows_function(const char *name) {
    if (missing) return NULL;
    if (!strcmp(name, "game_key")) return game_key;
    if (!strcmp(name, "game_mouse")) return game_mouse;
    return NULL;
}
int main(void) { @autoreleasepool {
    const uint8_t keys[] = {2,0,4,5,0,0,0,0}, mouse[] = {1,3,4,1}, zero[] = {0,5,6,1};
    for (int i = 0; i < 2; i++) {
        SteamInput_Create("Keyboard-1", "", "", 0, 0, 0, NULL, 0);
        SteamInput_Create("Mouse-1", "", "", 0, 0, 0, NULL, 0);
        focus = true;
        SteamInput_Send("Keyboard-1", keys, 8);
        SteamInput_Send("Keyboard-1", keys, 8);
        SteamInput_Send("Mouse-1", mouse, 4);
        focus = false;
        SteamInput_Destroy("Unrelated");
        SteamInput_Send("Mouse-1", zero, 3);
        if (!buttons || !pressed['A'] || !pressed['B'] || !pressed[0xa0]) wrong++;
        if (i) {
            SteamInput_Send("Mouse-1", zero, 4);
            if (buttons) wrong++;
            SteamInput_Send("Mouse-1", mouse, 4);
        }
        SteamInput_Destroy("Keyboard-1");
        SteamInput_Destroy("Mouse-1");
        SteamInput_Destroy("Keyboard-1");
        SteamInput_Destroy("Mouse-1");
        if (buttons || pressed['A'] || pressed['B'] || pressed[0xa0]) wrong++;
    }
    missing = true;
    SteamInput_Destroy("Keyboard-1");
    SteamInput_Destroy("Mouse-1");
    printf("keys=%u/%u buttons=%u/%u motion=%u calls=%u wrong=%u\n", down, up, clicks, releases, movement, mouse_calls, wrong);
    return wrong || down != 6 || up != 6 || clicks != 2 || releases != 2 || movement != 2 || mouse_calls != 4;
}}
