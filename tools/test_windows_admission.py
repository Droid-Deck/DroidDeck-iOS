# SPDX-License-Identifier: GPL-3.0-only
"""Exercise the actual Windows test entry with simulator-only dependencies."""
from pathlib import Path
import sys

src = Path("app/Games.m").read_text()
body = src[src.index("static bool prepare_windows(void) {"):src.index("// What Steam asks for when it starts a game")]
# No documents, debugger, profile access, Steam or real PE in this test.
body = body.replace('NSString *text = [NSString stringWithContentsOfFile:[documents stringByAppendingPathComponent:@"windows.txt"] encoding:NSUTF8StringEncoding error:&error];', 'NSString *text = input; error = inputError;')
body = body.replace('for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:common error:nil])', '(void)common; for (NSString *n in @[])')
body = body.replace('if (![NSFileManager.defaultManager fileExistsAtPath:[documents stringByAppendingPathComponent:@"debugger.txt"]]) shell_leave_debugger();', 'shell_leave_debugger();')
if 'NSFileManager' in body or 'stringWithContentsOfFile' in body:
    raise RuntimeError("Test isolation failed: check the Games.m fixture boundaries")
test = r'''
#import <Foundation/Foundation.h>
#import <mach/mach.h>
#include <stdarg.h>
#if !TARGET_OS_SIMULATOR
#error Simulator only
#endif
static int mode, attempts, starts, rejected, status, completions, releases, failure;
static NSString *input, *windows;
static NSError *inputError;
static int rejectedPreparation, rangeError;
static void (*done)(int);
static void probe_log(const char *fmt, ...) {
    if (!strcmp(fmt,"windows: test engine result %d")) {
        va_list args;
        va_start(args,fmt);
        status=va_arg(args,int);
        va_end(args);
        completions++;
    } else if (!strcmp(fmt,"windows: test launch request rejected")) rejected++;
    else {
        if (!strcmp(fmt,"windows: preparation rejected")) rejectedPreparation++;
        if (!strcmp(fmt,"windows: insufficient address range for test")) rangeError++;
        failure++;
    }
}
static kern_return_t sample_range(task_name_t t, task_flavor_t f, task_info_t data, mach_msg_type_number_t *count) {
    if (mode==1) return KERN_FAILURE;
    if (mode==2) *count=TASK_VM_INFO_REV2_COUNT-1;
    ((task_vm_info_t)data)->max_address=(mode==3 ? 454ULL : mode==6 ? 512ULL : 464ULL)<<30;
    return KERN_SUCCESS;
}
#define task_info sample_range
static bool prepare(void (*log)(const char *, ...)) { attempts++; return mode!=6; }
static void *lib;
static void *resolve(void *h,const char *name) { return mode==5 ? NULL : (void *)prepare; }
#define dlsym resolve
static bool load(void){return mode!=4;}
static NSString *windows_folder(void){return @"synthetic/windows";}
static NSString *put_together(NSString *s){abort();}
static void make_prefix(NSString *p,NSString *s,NSString *library){abort();}
static void link_proton(NSString *p,NSString *s){abort();}
static bool is_32bit(NSString *s){abort();}
static char *const *with_settings(NSString *s,char *const e[],NSMutableString *a,NSString *beside){abort();}
void shell_leave_debugger(void){ releases++; }
static bool game_start(NSString *p,NSString *exe,NSString *a,NSString *dir,char *const e[],void *client,void (*over)(int)){
    starts++;
    if (mode==7) return false;
    done=over;
    return true;
}
''' + body + r'''
#define CHECK(x) do { if (!(x)){printf("failed line=%d mode=%d\n",__LINE__,mode);return 1;} } while(0)
int main(void) { @autoreleasepool {
    CHECK(!enough_addresses((464ULL<<30)-1) && enough_addresses(464ULL<<30));
    input=nil;
    inputError=[NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadNoSuchFileError userInfo:nil];
    CHECK(!game_test() && !releases && !starts && !failure);
    inputError=nil;
    input=@"   ";
    CHECK(game_test() && failure==1 && !starts);
    input=@"sample.exe\n\n.\nNAME=value";
    for(mode=1;mode<=6;mode++){
        CHECK(game_test() && !starts && !completions && !done && failure==mode+1);
    }
    CHECK(attempts==1 && releases==7 && rejectedPreparation==1 && rangeError==1);
    mode=7;
    CHECK(game_test() && starts==1 && rejected==1 && !completions && !done);
    for(mode=8;mode<=9;mode++){
        int code=mode==8 ? 0 : 23;
        CHECK(game_test() && starts==mode-6 && done && completions==mode-8);
        done(code);
        done=NULL;
        CHECK(status==code && completions==mode-7);
    }
    CHECK(releases==10 && attempts==4);
    input=@"";
    CHECK(game_test() && releases==11 && failure==8 && starts==3 && !done);
    input=nil;
    inputError=[NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadNoPermissionError userInfo:nil];
    CHECK(game_test() && releases==12 && failure==9 && starts==3 && !done);
    CHECK(attempts==4 && completions==2);
    printf("synthetic=1 unreadable_handled=1 range_errors=%d prepare_rejected_at_512=%d empty_handled=1 preflight_errors=%d rejected=%d callbacks=%d boundary=pass\n",rangeError,rejectedPreparation,failure,rejected,completions);
    return 0;
}}
'''
Path(sys.argv[1]).write_text(test)
