// SPDX-License-Identifier: GPL-3.0-only
// Drive ControlsView and sample the published pad on the simulator.
#import "../app/Controls.m"
#if !TARGET_OS_SIMULATOR
#error Requires iOS Simulator
#endif
void steam_page_run(const char *script) {}
void cef_host_compose(int state) {}
void gamescope_start(UIWindow *w) {}
void gamescope_compose(bool game, int state) {}
@interface TouchToken : NSObject
@property(nonatomic) CGPoint position;
@property(nonatomic) NSTimeInterval timestamp;
@end
@implementation TouchToken
- (CGPoint)locationInView:(UIView *)v { return self.position; }
@end

int main(void) { @autoreleasepool {
    ControlsView *v = [[ControlsView alloc] initWithFrame:CGRectMake(0,0,932,430)];
    Control *a = [Control new], *b = [Control new], *stick = [Control new];
    a.kind = b.kind = BUTTON;
    a.low = PAD_A; b.low = PAD_B;
    stick.kind = STICK; stick.low = PAD_L3;
    a.at = CGPointMake(50, 50); b.at = CGPointMake(150, 50); stick.at = CGPointMake(250, 50);
    a.size = b.size = stick.size = CGSizeMake(60, 60);
    [v.controls addObjectsFromArray:@[a,b,stick]];
    TouchToken *left = [TouchToken new], *right = [TouchToken new], *thumb = [TouchToken new];
    left.position = a.at; right.position = b.at; thumb.position = CGPointMake(266, 50);
    left.timestamp = right.timestamp = thumb.timestamp = 10;
    [v touchesBegan:(id)[NSSet setWithObjects:left, right, thumb, nil] withEvent:nil];
    Pad before, after, tap, again, end;
    pad_read(&before);
    [v touchesCancelled:(id)[NSSet setWithObjects:left, thumb, nil] withEvent:nil];
    pad_read(&after);
    [v touchesEnded:(id)[NSSet setWithObject:right] withEvent:nil];
    pad_read(&tap);
    thumb.timestamp += .1;
    [v touchesBegan:(id)[NSSet setWithObject:thumb] withEvent:nil];
    pad_read(&again);
    [v touchesEnded:(id)[NSSet setWithObject:thumb] withEvent:nil];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.15]];
    pad_read(&end);
    printf("cancelHeld=%d otherHeld=%d neutral=%d tap=%d falseClick=%d released=%d\n",
           !!(after.low & PAD_A), !!(after.low & PAD_B), !after.lx, !!(tap.low & PAD_B), !!(again.low & PAD_L3), !end.low);
    return before.low != (PAD_A | PAD_B) || !before.lx || after.low != PAD_B || after.lx ||
           tap.low != PAD_B || !again.lx || (again.low & PAD_L3) || end.low || end.lx;
}}
