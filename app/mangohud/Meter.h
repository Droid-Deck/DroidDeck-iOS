// MangoHud's overlay (Meter.mm), for app/Gamescope.m. Main thread only.
#import <UIKit/UIKit.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct {
    int (*frames)(double *times, int max);  // when the last pictures were shown, the newest at the end
    float refresh;                          // the display's rate
    bool sharp, nearest;                    // the filter in use
    int sharpness;                          // as gamescope has it
} MeterState;
void meter_start(UIView *on);
void meter_show(int preset, MeterState now);  // MangoHud's presets 1 to 4, or 0 for none
#ifdef __cplusplus
}
#endif
