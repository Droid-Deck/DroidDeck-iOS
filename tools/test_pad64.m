// SPDX-License-Identifier: GPL-3.0-only
// Compile this translation unit alone for the iOS simulator, with -Wl,-export_dynamic.
#import "../app/Controls.m"
#include <assert.h>
#if !TARGET_OS_SIMULATOR
#error Simulator only
#endif
static int route=-1;
EX int steam_input_pad(int number, uint8_t *out){memset(out,0,20);return route;}
void steam_page_run(const char *s){}
void cef_host_compose(int state){}
void gamescope_start(UIWindow *w){}
void gamescope_compose(bool game,int state){}
static void show(int state){controls_game(show,state);}
int main(void) {
    Pad s,g;
    int leaked=0, fresh=0, reserved=0,wrong=0,dead=0;
    for(route=-1; route<=1; route++) for(int i=0;i<10;i++){
        real=on_screen=(Pad){0};publish();
        show(0);
        on_screen=(Pad){.low=PAD_A,.lx=24000,.rt=12000};publish();
        // A tap ending the game can happen entirely between two reads by Steam.
        controls_game(NULL,0);
        pad_read_steam(&s);
        if(s.low||s.lx||s.rt) leaked++;
        on_screen.low=PAD_B;publish();pad_read_steam(&s);
        if(s.low==PAD_B && !s.lx && !s.rt) fresh++;
        show(0);pad_read(&g);if(g.low||g.lx||g.rt) leaked++;
        on_screen=(Pad){.low=PAD_A|PAD_STEAM|PAD_RIGHT_TOUCH,.high=PAD_HIGH_QUICK,.right_x=21000};publish();
        controls_composition(1);pad_read_steam(&s);
        if((s.low&PAD_STEAM)&&s.high==PAD_HIGH_QUICK)reserved++;
        if(!!(s.low&PAD_A)!=(route>=0))wrong++;
        controls_composition(2);pad_read_steam(&s);
        if(s.low!=PAD_STEAM||s.high!=PAD_HIGH_QUICK||s.right_x)leaked++;
        on_screen=(Pad){0};publish();on_screen.low=PAD_Y;publish();
        pad_read_steam(&s);if(s.low!=PAD_Y)wrong++;
        controls_composition(0);pad_read(&g);if(g.low)leaked++;
        on_screen=(Pad){0};publish();controls_game(NULL,0);
        // A stick that rests beside its middle is not held.
        on_screen=(Pad){.lx=200};publish();show(0);on_screen.lx=20000;publish();pad_read(&g);if(g.lx!=20000)dead++;
        // Steam has a real controller from SDL, and must not have it twice.
        on_screen=(Pad){0};publish();real=(Pad){.low=PAD_X};pad_read(&g);if(g.low!=PAD_X)wrong++;
        pad_read_steam(&s);if(s.low)wrong++;
        real=(Pad){0};
        controls_game(NULL,0);
    }
    printf("transitions=30 leakedReads=%d fresh=%d reserved=%d wrongRoute=%d deadSticks=%d\n",leaked,fresh,reserved,wrong,dead);
    return leaked||fresh!=30||reserved!=30||wrong||dead;
}
