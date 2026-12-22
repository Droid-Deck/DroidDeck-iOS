#import <UIKit/UIKit.h>
#define EX __attribute__((visibility("default")))
#define STUB(name) EX long name(void) { shim_hit(#name); return 0; }
extern void shim_hit(const char *name);
// Answers any message with nil and names it in the log.
@interface MSAbsorb : NSObject
@end
