// Windows games that are not from Steam. On a Steam Deck one adds them on the desktop; here their folder comes from the Files app and is copied to
// Documents/Games, and Steam's page (steam-play.js) adds them to Steam as its "Add a Non-Steam Game" does, with Proton as their tool.
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *const KEPT = @"ownGames";  // what Steam has still to be told: {add: [[name, program]], remove: [program]}
#define SAVED NSUserDefaults.standardUserDefaults
#define FILES NSFileManager.defaultManager

static NSString *games(void) { return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"Games"]; }
NSArray<NSString *> *own_games(void) {
    NSPredicate *seen = [NSPredicate predicateWithFormat:@"NOT SELF BEGINSWITH '.'"];
    return [[[FILES contentsOfDirectoryAtPath:games() error:nil] filteredArrayUsingPredicate:seen] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)] ?: @[];
}
static void tell(NSString *what, NSArray *entry) {
    NSMutableDictionary *all = [[SAVED dictionaryForKey:KEPT] mutableCopy] ?: [NSMutableDictionary new];
    all[what] = [all[what] ?: @[] arrayByAddingObject:entry];
    [SAVED setObject:all forKey:KEPT];
}
// Steam for Mac takes only Mac programs into its library. The page adds this one, which does nothing, and then gives the entry the game's program.
static NSString *mac_program(void) {
    NSString *app = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"Game.app"], *in = [app stringByAppendingPathComponent:@"Contents"];
    [FILES createDirectoryAtPath:[in stringByAppendingPathComponent:@"MacOS"] withIntermediateDirectories:YES attributes:nil error:nil];
    [@{@"CFBundleExecutable": @"Game", @"CFBundleIdentifier": @"com.droiddeck.game", @"CFBundleName": @"Game", @"CFBundlePackageType": @"APPL"}
        writeToFile:[in stringByAppendingPathComponent:@"Info.plist"] atomically:YES];
    [@"#!/bin/sh\n" writeToFile:[in stringByAppendingPathComponent:@"MacOS/Game"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return app;
}
// For the page, and what it says when it has done one: {done: "add" or "remove", at: folder}
__attribute__((visibility("default"))) NSString *own_games_wanted(void) {
    NSMutableDictionary *all = [[SAVED dictionaryForKey:KEPT] mutableCopy] ?: [NSMutableDictionary new];
    if ([all[@"add"] count]) all[@"mac"] = mac_program();
    NSData *json = [NSJSONSerialization dataWithJSONObject:all options:0 error:nil];
    return [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
}
__attribute__((visibility("default"))) void own_games_done(NSData *json) {
    NSDictionary *said = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
    NSString *what = [said isKindOfClass:NSDictionary.class] ? said[@"done"] : nil;
    NSMutableDictionary *all = [[SAVED dictionaryForKey:KEPT] mutableCopy];
    if (![what isKindOfClass:NSString.class] || !all[what]) return;
    all[what] = [all[what] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSArray *e, NSDictionary *b) { return ![e.lastObject isEqual:said[@"at"]]; }]];
    [SAVED setObject:all forKey:KEPT];
}

// The programs in a game's folder, the likeliest first: near the top, then large ones. Installers and helpers are not among them if there is anything else.
static NSArray<NSString *> *programs(NSString *folder) {
    NSMutableArray<NSDictionary *> *found = [NSMutableArray new], *other = [NSMutableArray new];
    NSDirectoryEnumerator *all = [FILES enumeratorAtPath:folder];
    for (NSString *f in all) {
        if (all.level >= 6) [all skipDescendants];
        if ([f.pathExtension caseInsensitiveCompare:@"exe"] || ![all.fileAttributes.fileType isEqual:NSFileTypeRegular]) continue;
        bool helper = [f rangeOfString:@"redist|setup|unins|crash|report|dotnet|directx|dxweb|helper" options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].length;
        [helper ? other : found addObject:@{@"at": f, @"deep": @(all.level), @"size": @(all.fileAttributes.fileSize)}];
    }
    NSArray *order = @[[NSSortDescriptor sortDescriptorWithKey:@"deep" ascending:YES], [NSSortDescriptor sortDescriptorWithKey:@"size" ascending:NO]];
    return [[found.count ? found : other sortedArrayUsingDescriptors:order] valueForKey:@"at"];
}

@interface OwnGames : NSObject <UIDocumentPickerDelegate>
@property(nonatomic, weak) UIViewController *on;
@property(nonatomic, copy) void (^said)(NSString *what, bool busy);
@end
static OwnGames *asking;
@implementation OwnGames
- (void)say:(NSString *)what busy:(bool)busy {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.said(what, busy);
        if (!busy) asking = nil;
    });
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)p { asking = nil; }
- (void)documentPicker:(UIDocumentPickerViewController *)p didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *from = urls.firstObject;
    NSString *name = from.lastPathComponent, *to = [games() stringByAppendingPathComponent:name], *part = [games() stringByAppendingPathComponent:@".part"];
    // What Files calls "On My iPhone", which it offers to open like any folder
    if ([name isEqual:@"File Provider Storage"]) return [self say:@"Open the game's own folder, then press Open" busy:false];
    if ([FILES fileExistsAtPath:to]) return [self say:[NSString stringWithFormat:@"%@ is there already", name] busy:false];
    [self say:[NSString stringWithFormat:@"Copying %@", name] busy:true];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        bool open = [from startAccessingSecurityScopedResource];
        __block NSError *bad = nil;
        NSError *late = nil;
        [FILES removeItemAtPath:part error:nil];
        [FILES createDirectoryAtPath:games() withIntermediateDirectories:YES attributes:nil error:nil];
        [[NSURL fileURLWithPath:games()] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
        [[NSFileCoordinator new] coordinateReadingItemAtURL:from options:0 error:&late byAccessor:^(NSURL *url) {
            NSArray *in = programs(url.path);
            if (!in.count) { bad = [NSError errorWithDomain:@"DroidDeck" code:1 userInfo:@{NSLocalizedDescriptionKey: @"There is no Windows program in that folder"}]; return; }
            NSError *e = nil;
            if (![FILES copyItemAtPath:url.path toPath:part error:&e] || ![FILES moveItemAtPath:part toPath:to error:&e]) bad = e;
        }];
        if (open) [from stopAccessingSecurityScopedResource];
        if (bad ?: late) {
            [FILES removeItemAtPath:part error:nil];
            return [self say:(bad ?: late).localizedDescription busy:false];
        }
        NSArray *all = programs(to);
        dispatch_async(dispatch_get_main_queue(), ^{ [self choose:all of:name]; });
    });
}
- (void)choose:(NSArray<NSString *> *)all of:(NSString *)name {
    void (^add)(NSString *) = ^(NSString *program) {
        tell(@"add", @[name, [[games() stringByAppendingPathComponent:name] stringByAppendingPathComponent:program]]);
        [self say:[NSString stringWithFormat:@"%@ will be in your library when Steam starts", name] busy:false];
    };
    if (all.count < 2 || !self.on) return add(all.firstObject);
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Which program starts the game?" message:name preferredStyle:UIAlertControllerStyleAlert];
    for (NSString *p in [all subarrayWithRange:NSMakeRange(0, MIN(all.count, 6))]) [a addAction:[UIAlertAction actionWithTitle:p style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { add(p); }]];
    [self.on presentViewController:a animated:YES completion:nil];
}
@end

void own_game_add(UIViewController *on, void (^said)(NSString *what, bool busy)) {
    if (asking) return;
    asking = [OwnGames new];
    asking.on = on; asking.said = said;
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder]];
    p.delegate = asking;
    [on presentViewController:p animated:YES completion:nil];
}
void own_game_remove(NSString *name) {
    NSString *at = [games() stringByAppendingPathComponent:name];
    if (!name.length || [name containsString:@"/"] || ![FILES removeItemAtPath:at error:nil]) return;
    NSMutableDictionary *all = [[SAVED dictionaryForKey:KEPT] mutableCopy];
    NSString *within = [at stringByAppendingString:@"/"];
    NSArray *left = [all[@"add"] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSArray *e, NSDictionary *b) { return ![e.lastObject hasPrefix:within]; }]];
    bool told = [left count] == [all[@"add"] count];
    if (!told) { all[@"add"] = left; [SAVED setObject:all forKey:KEPT]; }
    else tell(@"remove", @[[@"/Documents/Games/" stringByAppendingFormat:@"%@/", name]]);
}
