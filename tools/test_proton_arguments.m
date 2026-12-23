// SPDX-License-Identifier: GPL-3.0-only
// Link with app/Proton.m and pass a Proton script as text. No script is executed.
#import <Foundation/Foundation.h>

extern NSDictionary *proton_settings(NSString *, char *const [], NSMutableArray *);

int main(int argc, char **argv) { @autoreleasepool {
    if (argc != 2 || ![NSFileManager.defaultManager isReadableFileAtPath:@(argv[1])]) return 2;
    NSString *script = @(argv[1]);
    NSArray *cases = @[
        @[@"cmdlineappend:a,cmdlineappend:b", @[@"a", @"b"]],
        @[@"cmdlineappend:a\\,b", @[@"a,b"]],
        @[@"cmdlineappend:a\\\\,cmdlineappend:b", @[@"a\\", @"b"]],
        @[@"cmdlineappend:a\\\\\\,b", @[@"a\\,b"]],
        @[@"cmdlineappend:a\\\\\\\\,cmdlineappend:b", @[@"a\\\\", @"b"]],
        @[@"cmdlineappend:a\\\\,noforcelgadd", @[@"a\\"], @"0"],
        @[@"cmdlineappend:,cmdlineappend:β", @[@"", @"β"]],
        @[@"cmdlineappend:a\\,b\\,c,cmdlineappend:d", @[@"a,b,c", @"d"]],
        @[@"cmdlineappend:path\\\\", @[@"path\\"]],
        @[@"cmdlineappend:a\x01z", @[@"a\x01z"]],
        @[@"noforcelgadd,cmdlineappend:b", @[@"b"], @"0"],
        @[@"", @[]]
    ];
    unsigned failures = 0, index = 0;
    for (NSArray *test in cases) {
        index++;
        NSString *entry = [@"STEAM_COMPAT_CONFIG=" stringByAppendingString:test[0]];
        char *env[] = {(char *)entry.UTF8String, NULL};
        NSMutableArray *args = [NSMutableArray array];
        NSDictionary *settings = proton_settings(script, env, args);
        BOOL flagOK = test.count < 3 || [settings[@"WINE_LARGE_ADDRESS_AWARE"] isEqual:test[2]];
        if (![args isEqual:test[1]] || !flagOK) {
            printf("case=%u argumentsOK=%d flagOK=%d\n", index, [args isEqual:test[1]], flagOK);
            failures++;
        }
    }
    printf("cases=%lu failures=%u\n", (unsigned long)cases.count, failures);
    return failures != 0;
}}
