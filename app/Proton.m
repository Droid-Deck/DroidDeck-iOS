// What Proton's own script would set up for a game: Valve's fixes for single games, what their owners chose with PROTON_..., and FEX's settings. The
// tables are Valve's and change with every Proton, so they are read from the script that Steam downloaded. This follows the few kinds of lines that the
// script uses for them; a condition or a line of any other kind is left out.
#import <Foundation/Foundation.h>

typedef NSMutableDictionary<NSString *, NSString *> Values;
@interface ProtonLine : NSObject { @public int indent; NSString *text; }
@end
@implementation ProtonLine
@end
@interface ProtonScript : NSObject {
    NSArray<ProtonLine *> *lines;
    NSMutableSet *config;
    Values *env, *overrides, *names;
    NSDictionary *steam;                        // the environment that Steam gave, which os.environ is
    NSMutableDictionary<NSString *, Values *> *tables;
}
@end

static NSRegularExpression *expression(NSString *pattern) {
    static NSMutableDictionary *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ all = [NSMutableDictionary new]; });
    @synchronized (all) { return all[pattern] ?: (all[pattern] = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil]); }
}
// The groups of a pattern that has to fit the whole text
static NSArray<NSString *> *fits(NSString *text, NSString *pattern) {
    NSTextCheckingResult *m = [expression([NSString stringWithFormat:@"^(?:%@)$", pattern]) firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    if (!m) return nil;
    NSMutableArray *groups = [NSMutableArray new];
    for (NSUInteger i = 0; i < m.numberOfRanges; i++) [groups addObject:[m rangeAtIndex:i].location == NSNotFound ? @"" : [text substringWithRange:[m rangeAtIndex:i]]];
    return groups;
}
static NSArray<NSString *> *strings(NSString *text) {
    NSMutableArray *all = [NSMutableArray new];
    for (NSTextCheckingResult *m in [expression(@"([\"'])(.*?)\\1") matchesInString:text options:0 range:NSMakeRange(0, text.length)]) [all addObject:[text substringWithRange:[m rangeAtIndex:2]]];
    return all;
}
// Cuts at a word that stands outside of quotes and brackets.
static NSArray<NSString *> *split(NSString *text, NSString *at) {
    NSMutableArray *parts = [NSMutableArray new];
    int deep = 0;
    unichar quote = 0;
    NSUInteger from = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (quote) { if (c == quote) quote = 0; continue; }
        if (c == '"' || c == '\'') quote = c;
        else if (strchr("([{", c) && c) deep++;
        else if (strchr(")]}", c) && c) deep--;
        else if (!deep && i + at.length <= text.length && [text compare:at options:0 range:NSMakeRange(i, at.length)] == NSOrderedSame) {
            [parts addObject:[text substringWithRange:NSMakeRange(from, i - from)]];
            from = i + at.length;
            i = from - 1;
        }
    }
    [parts addObject:[text substringFromIndex:from]];
    return parts;
}

@implementation ProtonScript
// Lines without comments; what goes on in brackets or after a backslash is one line.
- (instancetype)initWithScript:(NSString *)script environment:(NSDictionary *)given {
    self = [super init];
    steam = given;
    env = [given mutableCopy]; config = [NSMutableSet new]; overrides = [Values new]; names = [Values new]; tables = [NSMutableDictionary new];
    NSMutableArray *all = [NSMutableArray new];
    ProtonLine *open = nil;
    int deep = 0;
    for (NSString *raw in [script componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        unichar quote = 0;
        NSUInteger end = raw.length, start = 0;
        while (start < raw.length && [raw characterAtIndex:start] == ' ') start++;
        for (NSUInteger i = start; i < raw.length; i++) {
            unichar c = [raw characterAtIndex:i];
            if (quote) { if (c == '\\') i++; else if (c == quote) quote = 0; continue; }
            if (c == '"' || c == '\'') quote = c;
            else if (c == '#') { end = i; break; }
            else if (c == '(' || c == '[' || c == '{') deep++;
            else if (c == ')' || c == ']' || c == '}') deep--;
        }
        NSString *text = [[raw substringWithRange:NSMakeRange(start, end - start)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        bool more = [text hasSuffix:@"\\"];
        if (more) text = [text substringToIndex:text.length - 1];
        if (open) open->text = [open->text stringByAppendingFormat:@" %@", text];
        else if (text.length) { open = [ProtonLine new]; open->indent = (int)start; open->text = text; [all addObject:open]; }
        if (deep <= 0 && !more) { open = nil; deep = 0; }
    }
    lines = all;
    for (ProtonLine *l in lines) {
        NSArray *t = l->indent ? nil : fits(l->text, @"(\\w+) = (\\{.*\\})");
        if (t && ![t[2] containsString:@": {"]) tables[t[1]] = [self table:t[2]];
    }
    return self;
}
- (Values *)table:(NSString *)text {
    Values *v = [Values new];
    for (NSString *pair in split([text substringWithRange:NSMakeRange(1, text.length - 2)], @",")) {
        NSArray *s = strings(pair);
        if (s.count == 2) v[s[0]] = s[1];
    }
    return v;
}
// A text, where the script has one or takes it from somewhere. nil: not known, or not there
- (NSString *)value:(NSString *)text {
    NSArray *m;
    if ((m = fits(text, @"([\"'])([^\"']*)\\1"))) return m[2];
    if ((m = fits(text, @"os\\.environ(?:\\.get\\(|\\[)[\"'](\\w+)[\"'].*"))) return steam[m[1]];
    if ((m = fits(text, @"(?:self|g_session)\\.env(?:\\.get\\(|\\[)[\"'](\\w+)[\"'].*"))) return env[m[1]];
    if ((m = fits(text, @"(\\w+)\\[(\\w+)\\]"))) return names[m[2]] ? tables[m[1]][names[m[2]]] : nil;
    return names[text];
}
// 1: yes, 0: no, -1: not known
- (int)holds:(NSString *)text {
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSArray<NSString *> *parts = split(text, @" or ");
    if (parts.count > 1) {
        int all = 0;
        for (NSString *p in parts) { int is = [self holds:p]; if (is == 1) return 1; if (is < 0) all = -1; }
        return all;
    }
    if ((parts = split(text, @" and ")).count > 1) {
        int all = 1;
        for (NSString *p in parts) { int is = [self holds:p]; if (!is) return 0; if (is < 0) all = -1; }
        return all;
    }
    if ([text hasPrefix:@"not "]) { int is = [self holds:[text substringFromIndex:4]]; return is < 0 ? is : !is; }
    if ([text hasPrefix:@"("] && [text hasSuffix:@")"]) return [self holds:[text substringWithRange:NSMakeRange(1, text.length - 2)]];
    NSArray *m;
    if ((m = fits(text, @"self\\.check_environment\\(\"(\\w+)\", \"(\\w+)\"\\)"))) return [self choice:m[1] for:m[2]];
    if ((m = fits(text, @"platform\\.machine\\(\\) == [\"'](\\w+)[\"']"))) return [m[1] isEqual:@"aarch64"];
    if ((m = fits(text, @"nonzero\\((.*)\\)"))) { NSString *v = [self value:m[1]]; return v.length && ![v isEqual:@"0"]; }
    if ((m = fits(text, @"(.+?) (==|!=) (.+)"))) {
        NSString *a = [self value:m[1]], *b = [self value:m[3]];
        return b ? [a isEqual:b] == [m[2] isEqual:@"=="] : -1;
    }
    if ((m = fits(text, @"(.+?) (not in|in) (.+)"))) {
        NSString *what = [self value:m[1]], *in = m[3];
        bool wanted = [m[2] isEqual:@"in"], is;
        if ([in hasPrefix:@"["]) is = what && [strings(in) containsObject:what];
        else if ([in isEqual:@"os.environ"]) is = steam[what ?: @""];
        else if ([in hasSuffix:@".env"]) is = env[what ?: @""];
        else if ([in hasSuffix:@".compat_config"]) is = [config containsObject:what ?: @""];
        else if ([in hasSuffix:@".dlloverrides"]) is = overrides[what ?: @""];
        else if (tables[in]) is = tables[in][what ?: @""];
        else if ([self value:in]) is = what && [[self value:in] containsString:what];
        else return -1;
        return is == wanted;
    }
    return -1;
}
// A PROTON_... that the player set turns a fix on or off.
- (int)choice:(NSString *)variable for:(NSString *)name {
    NSString *v = env[variable];
    if (!v) return 0;
    if (v.length && ![v isEqual:@"0"]) [config addObject:name]; else [config removeObject:name];
    return 1;
}
- (void)obey:(NSString *)text {
    NSArray *m;
    NSString *v;
    if ((m = fits(text, @"(?:ret|self\\.compat_config)\\.add\\(\"(\\w+)\"\\)"))) [config addObject:m[1]];
    else if ((m = fits(text, @"self\\.compat_config\\.discard\\(\"(\\w+)\"\\)"))) [config removeObject:m[1]];
    else if ((m = fits(text, @"self\\.env\\[[\"'](\\w+)[\"']\\] = (.+)"))) { if ((v = [self value:m[2]])) env[m[1]] = v; }
    else if ((m = fits(text, @"self\\.env\\.setdefault\\([\"'](\\w+)[\"'], (.+)\\)"))) { if (!env[m[1]] && (v = [self value:m[2]])) env[m[1]] = v; }
    else if ((m = fits(text, @"append_to_env_str\\(self\\.env, \"(\\w+)\", (\".*\"), \"(.)\"\\)"))) env[m[1]] = env[m[1]].length ? [NSString stringWithFormat:@"%@%@%@", env[m[1]], m[3], [self value:m[2]]] : [self value:m[2]];
    else if ((m = fits(text, @"\\w+\\.dlloverrides\\[\"([^\"]+)\"\\] = \"([^\"]*)\""))) overrides[m[1]] = m[2];
    else if ((m = fits(text, @"del \\w+\\.dlloverrides\\[\"([^\"]+)\"\\]"))) [overrides removeObjectForKey:m[1]];
    else if ((m = fits(text, @"self\\.dlloverrides = (\\{.*\\})"))) [overrides addEntriesFromDictionary:[self table:m[1]]];
    else if ([text hasPrefix:@"self.check_environment("]) [self holds:text];
    else if ((m = fits(text, @"(\\w+) = (.+)"))) names[m[1]] = [self value:m[2]];
}
// The lines of one block; returns where it ends.
- (NSUInteger)follow:(NSUInteger)i does:(bool)does {
    int indent = lines[i]->indent, answered = 0;  // 1: a branch before was taken, or it is not known whether it would be
    while (i < lines.count && lines[i]->indent >= indent) {
        NSString *t = lines[i]->text;
        bool block = i + 1 < lines.count && lines[i + 1]->indent > indent && [t hasSuffix:@":"];
        if (!block) { if (does) [self obey:t]; i++; continue; }
        NSArray *m = fits(t, @"(if|elif) (.+):");
        bool go = false;
        if (m) {
            if ([m[1] isEqual:@"if"]) answered = 0;
            int is = does && !answered ? [self holds:m[2]] : 0;
            go = is == 1;
            if (is) answered = 1;
        } else if ([t isEqual:@"else:"]) go = !answered;
        else go = [t isEqual:@"try:"];
        i = [self follow:i + 1 does:does && go];
    }
    return i;
}
- (void)function:(NSString *)name of:(NSString *)class {
    bool in = !class;
    for (NSUInteger i = 0; i + 1 < lines.count; i++) {
        if (class && [lines[i]->text hasPrefix:[NSString stringWithFormat:@"class %@", class]]) in = true;
        if (in && [lines[i]->text hasPrefix:[NSString stringWithFormat:@"def %@(", name]]) { [self follow:i + 1 does:true]; return; }
    }
}
- (NSDictionary *)settings:(NSMutableArray *)arguments {
    [self function:@"default_compat_config" of:nil];
    // What Steam knows about the game: names with commas between them, and arguments for the game, in which a comma has a backslash before it
    NSString *more = steam[@"STEAM_COMPAT_CONFIG"];
    NSString *prefix = @"cmdlineappend:";
    for (NSUInteger start = 0; start < more.length;) {
        NSRange rest = NSMakeRange(start, more.length - start);
        BOOL argument = [more rangeOfString:prefix options:NSAnchoredSearch range:rest].location == start;
        NSUInteger end = start, slashes = 0;
        // Proton escapes a comma only after an odd run of backslashes in an argument.
        for (; end < more.length; end++) {
            unichar c = [more characterAtIndex:end];
            if (c == ',' && (!argument || !(slashes & 1))) break;
            slashes = c == '\\' ? slashes + 1 : 0;
        }
        NSString *one = [more substringWithRange:NSMakeRange(start, end - start)];
        if (argument) {
            NSString *value = [[one substringFromIndex:prefix.length] stringByReplacingOccurrencesOfString:@"\\," withString:@","];
            [arguments addObject:[value stringByReplacingOccurrencesOfString:@"\\\\" withString:@"\\"]];
        } else if (one.length) [config addObject:one];
        start = end + 1;
    }
    [self function:@"__init__" of:@"Session"];
    [self function:@"init_session" of:nil];
    // From init_wine, whose other lines are about folders: where Steam writes which controller is behind its virtual one
    if (!env[@"SteamVirtualGamepadInfo"] && steam[@"SteamVirtualGamepadInfo_Proton"]) env[@"SteamVirtualGamepadInfo"] = steam[@"SteamVirtualGamepadInfo_Proton"];
    NSMutableArray *all = [NSMutableArray new];
    if ([steam[@"WINEDLLOVERRIDES"] length]) [all addObject:steam[@"WINEDLLOVERRIDES"]];
    for (NSString *dll in [overrides.allKeys sortedArrayUsingSelector:@selector(compare:)]) [all addObject:[NSString stringWithFormat:@"%@=%@", dll, overrides[dll]]];
    env[@"WINEDLLOVERRIDES"] = [all componentsJoinedByString:@";"];
    // Proton writes these into a file for FEX, whose own variables do the same.
    NSString *chosen = steam[@"STEAM_COMPAT_FEX_CONFIG"], *tso = steam[@"STEAM_FEX_TSOENABLED"], *blocks = steam[@"STEAM_FEX_MULTIBLOCK"];
    if (chosen.length) { tso = [chosen containsString:@"TSOEnabled:1"] ? @"1" : @"0"; blocks = [chosen containsString:@"Multiblock:1"] ? @"1" : @"0"; }
    if (tso.length && !env[@"FEX_TSOENABLED"]) env[@"FEX_TSOENABLED"] = tso;
    if (blocks.length && !env[@"FEX_MULTIBLOCK"]) env[@"FEX_MULTIBLOCK"] = blocks;
    // PROTON_USE_WINED3D: Proton's script then takes Wine's Direct3D over DXVK's. Ours over DXMT's is Direct3D 9, the one there is a second of.
    if ([config containsObject:@"wined3d"] && !env[@"MADEIRA_D3D9"]) env[@"MADEIRA_D3D9"] = @"wined3d";
    NSMutableDictionary *new = [NSMutableDictionary new];
    for (NSString *n in env) if (![env[n] isEqual:steam[n]]) new[n] = env[n];
    return new;
}
@end

// The variables to add to those that Steam gave; arguments gets what the game's command line needs besides.
NSDictionary *proton_settings(NSString *script, char *const given[], NSMutableArray *arguments) {
    NSString *text = [NSString stringWithContentsOfFile:script encoding:NSUTF8StringEncoding error:nil];
    NSMutableDictionary *steam = [NSMutableDictionary new];
    for (int i = 0; given[i]; i++) {
        const char *is = strchr(given[i], '=');
        NSString *name = is ? [[NSString alloc] initWithBytes:given[i] length:is - given[i] encoding:NSUTF8StringEncoding] : nil, *value = is ? [NSString stringWithUTF8String:is + 1] : nil;
        if (name && value) steam[name] = value;
    }
    return text ? [[[ProtonScript alloc] initWithScript:text environment:steam] settings:arguments] : @{};
}
