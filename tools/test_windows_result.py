# SPDX-License-Identifier: GPL-3.0-only
"""Generate a simulator test for the request/termination boundary in Games.m."""
from pathlib import Path
import sys

source = Path("app/Games.m").read_text()
start = source.index("bool game_test(void) {")
callback = source.find("static void test_ended(int code) {")
result = source.index("game_start(prefix, line[0]", start)
stop = source.index("\n}", result)
# Exercise the exact dispatch and callback without a runtime, files or debugger.
test = r'''
#import <Foundation/Foundation.h>
#include <stdarg.h>
#if !TARGET_OS_SIMULATOR
#error Simulator only
#endif
static BOOL accept;
static int calls, rejected, finished, unexpected, status;
static void (*done)(int);
void probe_log(const char *fmt, ...) {
    if (!strcmp(fmt,"windows: test launch request rejected")) rejected++;
    else if (!strcmp(fmt,"windows: test engine result %d")) {
        va_list a;
        va_start(a,fmt);
        status=va_arg(a,int);
        va_end(a);
        finished++;
    } else unexpected++;
}
static char *const *with_settings(NSString *s,char *const e[],NSMutableString *a,NSString *beside){return e;}
static bool game_start(NSString *p,NSString *exe,NSString *a,NSString *dir,char *const e[],void *client,void (*over)(int)){
    calls++;
    done=accept?over:NULL;
    return accept;
}
''' + (source[callback:source.index("\n}",callback)+2] if callback >= 0 else "") + r'''
static bool dispatch_request(void) {
    NSString *prefix=@"",*proton=nil;
    NSArray *line=@[@"sample",@"",@"."];
    char *given[]={NULL};
    NSMutableString *arguments=[NSMutableString new];
''' + source[source.rindex("\n",start,result)+1:stop] + r'''
}
int main(void) { @autoreleasepool {
    int errors=0;
    accept=NO;
    if(!dispatch_request() || rejected!=1 || finished || done) errors++;
    accept=YES;
    // Windows.m also reports -1 if the server never became ready.
    const int results[]={0,23,-1};
    for(int i=0;i<3;i++){
        int code=results[i];
        if(!dispatch_request() || finished!=i || !done) errors++;
        if(done) done(code);
        if(finished!=i+1 || status!=code) errors++;
    }
    printf("requests=%d rejected=%d completions=%d unexpected=%d errors=%d\n",calls,rejected,finished,unexpected,errors);
    return errors || calls!=4 || rejected!=1 || unexpected;
}}
'''
Path(sys.argv[1]).write_text(test)
