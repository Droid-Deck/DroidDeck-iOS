// The Mac's sound devices for Steam and Chromium: one, which is whatever the iPhone plays on. iOS has no interface for devices, and its
// output unit has another name; besides that, Chromium's own sound code runs as it is.
#import <AVFAudio/AVFAudio.h>
#import <AudioToolbox/AudioToolbox.h>
#import <UIKit/UIKit.h>
#include <pthread.h>
#define EX __attribute__((visibility("default")))
extern void probe_log(const char *fmt, ...);

enum { SYSTEM = 1, SPEAKER = 100, STREAM = 101, UNKNOWN = 'who?', THIS_DEVICE = 2000 /* kAudioOutputUnitProperty_CurrentDevice */ };
typedef struct { UInt32 selector, scope, element; } Address;
typedef struct { void *in; UInt32 in_size; void *out; UInt32 out_size; } Translation;
static CFStringRef const uid = CFSTR("iPhone");

// The output unit. An app has one that is dependable: opening and closing several ends in a trap inside Apple's code. So Chromium's units are of
// the kind that only converts, and this one asks each that plays and adds them up. It is off while none does.
enum { UNITS = 32, FRAMES = 4096 };
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;       // for the list; the sound thread never waits for it
static pthread_mutex_t switching = PTHREAD_MUTEX_INITIALIZER;  // for turning the output on and off
static AudioUnit playing[UNITS], output;
static float loudest;
static const AudioStreamBasicDescription stereo = {48000, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, 4, 1, 4, 2, 32};

static OSStatus mix(void *own, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *when, UInt32 bus, UInt32 frames, AudioBufferList *to) {
    static float part[2][FRAMES];
    for (int c = 0; c < 2; c++) memset(to->mBuffers[c].mData, 0, to->mBuffers[c].mDataByteSize);
    if (frames > FRAMES || pthread_mutex_trylock(&lock)) return noErr;
    for (int i = 0; i < UNITS; i++) {
        if (!playing[i]) continue;
        struct { UInt32 count; AudioBuffer buffer[2]; } from = {2, {{1, frames * 4, part[0]}, {1, frames * 4, part[1]}}};
        AudioUnitRenderActionFlags f = 0;
        if (AudioUnitRender(playing[i], &f, when, 0, frames, (AudioBufferList *)&from)) continue;
        for (int c = 0; c < 2; c++) {
            const float *in = from.buffer[c].mData;
            float *out = to->mBuffers[c].mData;
            for (UInt32 n = 0; n < frames; n++) { out[n] += in[n]; loudest = MAX(loudest, fabsf(out[n])); }
        }
    }
    pthread_mutex_unlock(&lock);
    return noErr;
}
static AudioUnit new_unit(UInt32 kind) {
    AudioUnit u = NULL;
    AudioComponentInstanceNew(AudioComponentFindNext(NULL, &(AudioComponentDescription){kAudioUnitType_Output, kind, kAudioUnitManufacturer_Apple}), &u);
    return u;
}
static OSStatus set_playing(AudioUnit unit, bool on) {
    OSStatus bad = noErr;
    pthread_mutex_lock(&switching);
    int count = 0, room = -1;
    pthread_mutex_lock(&lock);
    for (int i = 0; i < UNITS; i++) {
        if (playing[i] == unit) playing[i] = NULL;
        if (playing[i]) count++; else room = i;
    }
    if (on && room >= 0) { playing[room] = unit; count++; }
    pthread_mutex_unlock(&lock);
    if (count && !output) {
        output = new_unit(kAudioUnitSubType_RemoteIO);
        AudioUnitSetProperty(output, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &stereo, sizeof stereo);
        AudioUnitSetProperty(output, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &(UInt32){FRAMES}, 4);
        AudioUnitSetProperty(output, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &(AURenderCallbackStruct){mix}, sizeof(AURenderCallbackStruct));
        bad = AudioUnitInitialize(output);
        probe_log("sound: output %s, %d", output ? "made" : "NOT made", (int)bad);
    }
    if (!bad) bad = count ? AudioOutputUnitStart(output) : output ? AudioOutputUnitStop(output) : noErr;
    pthread_mutex_unlock(&switching);
    static int said, told;
    if (!count && loudest > 0 && !told++) probe_log("sound: heard, %.2f at its loudest", loudest);
    if (bad && said++ < 5) probe_log("sound: could not be turned %s, %d", count ? "on" : "off", (int)bad);
    return bad;
}
// After a call, or after another app was in front, iOS leaves the sound off until it is started again.
static void play_on(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [AVAudioSession.sharedInstance setActive:YES error:nil];
        set_playing(NULL, false);
    });
}
static AVAudioSession *session(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSError *e = nil;
        // Heard with the ring switch on silent too, as games are, and beside music from another app
        [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:&e];
        [AVAudioSession.sharedInstance setActive:YES error:&e];
        probe_log("sound: %.0f Hz, %s", AVAudioSession.sharedInstance.sampleRate, e ? e.localizedDescription.UTF8String : "ready");
        [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            if ([n.userInfo[AVAudioSessionInterruptionTypeKey] intValue] == AVAudioSessionInterruptionTypeEnded) play_on();
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *n) { play_on(); }];
    });
    return AVAudioSession.sharedInstance;
}

// What a device or the system says of itself, into `out` of at least 128 bytes; its size, or -1 if it does not know that
static int answer(UInt32 object, const Address *a, void *out) {
    #define SAY(type, ...) do { type v[] = {__VA_ARGS__}; memcpy(out, v, sizeof v); return sizeof v; } while (0)
    bool input = a->scope == 'inpt';
    double rate = session().sampleRate;
    if (object == SYSTEM) switch (a->selector) {
        case 'dev#': case 'dOut': case 'sOut': SAY(UInt32, SPEAKER);
        case 'dIn ': SAY(UInt32, 0);
    }
    if (object == SPEAKER) switch (a->selector) {
        case 'lnam': case 'lmak': case 'uid ': case 'muid': SAY(CFStringRef, CFRetain(uid));
        case 'tran': SAY(UInt32, 'bltn');
        case 'livn': SAY(UInt32, 1);
        case 'hogm': SAY(pid_t, -1);
        case 'nsrt': SAY(Float64, rate);
        case 'nsr#': SAY(AudioValueRange, {rate, rate});
        case 'fsiz': SAY(UInt32, (UInt32)lround(session().IOBufferDuration * rate));
        case 'fsz#': SAY(AudioValueRange, {128, 4096});
        case 'ltnc': SAY(UInt32, (UInt32)(session().outputLatency * rate));
        case 'saft': SAY(UInt32, 0);
        case 'stm#': if (input) return 0; SAY(UInt32, STREAM);
        case 'slay': SAY(AudioBufferList, {.mNumberBuffers = !input, .mBuffers = {{.mNumberChannels = input ? 0 : 2}}});
        case 'srnd': {
            if (input) return -1;
            AudioChannelLayout *l = out;
            size_t size = offsetof(AudioChannelLayout, mChannelDescriptions) + 2 * sizeof(AudioChannelDescription);
            memset(l, 0, size);
            l->mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions;
            l->mNumberChannelDescriptions = 2;
            l->mChannelDescriptions[0].mChannelLabel = kAudioChannelLabel_Left;
            (&l->mChannelDescriptions[0])[1].mChannelLabel = kAudioChannelLabel_Right;
            return (int)size;
        }
    }
    if (object == STREAM) switch (a->selector) {
        case 'sdir': case 'ltnc': SAY(UInt32, 0);
        case 'sfmt': SAY(AudioStreamBasicDescription, {rate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 8, 1, 8, 2, 32});
    }
    return -1;
}
static bool is_text(UInt32 selector) { return selector == 'lnam' || selector == 'lmak' || selector == 'uid ' || selector == 'muid'; }

EX OSStatus ZudioObjectGetPropertyData(UInt32 object, const Address *a, UInt32 known_size, const void *known, UInt32 *size, void *out) {
    if (object == SYSTEM && a->selector == 'duid' && *size >= sizeof(Translation)) {
        Translation *t = out;
        CFStringRef wanted = *(CFStringRef *)t->in;
        *(UInt32 *)t->out = wanted && CFEqual(wanted, uid) ? SPEAKER : 0;
        return noErr;
    }
    if (object == SYSTEM && a->selector == 'uidd' && known && *size >= sizeof(UInt32)) {
        CFStringRef wanted = *(CFStringRef *)known;
        *(UInt32 *)out = wanted && CFEqual(wanted, uid) ? SPEAKER : 0;
        *size = sizeof(UInt32);
        return noErr;
    }
    _Alignas(16) char v[128];
    int n = answer(object, a, v);
    if (n < 0) return UNKNOWN;
    if (is_text(a->selector) && *size < sizeof(CFStringRef)) { CFRelease(uid); return kAudio_ParamError; }
    *size = MIN(*size, (UInt32)n);
    memcpy(out, v, *size);
    return noErr;
}
EX OSStatus ZudioObjectGetPropertyDataSize(UInt32 object, const Address *a, UInt32 known_size, const void *known, UInt32 *size) {
    _Alignas(16) char v[128];
    int n = object == SYSTEM && a->selector == 'duid' ? (int)sizeof(Translation) : object == SYSTEM && a->selector == 'uidd' ? 4 : answer(object, a, v);
    if (n < 0) return UNKNOWN;
    if (is_text(a->selector)) CFRelease(uid);
    *size = n;
    return noErr;
}
EX Boolean ZudioObjectHasProperty(UInt32 object, const Address *a) { UInt32 n; return !ZudioObjectGetPropertyDataSize(object, a, 0, NULL, &n); }
EX OSStatus ZudioObjectIsPropertySettable(UInt32 object, const Address *a, Boolean *can) { *can = false; return ZudioObjectHasProperty(object, a) ? noErr : UNKNOWN; }
// iOS decides on these two; the output unit converts.
EX OSStatus ZudioObjectSetPropertyData(UInt32 object, const Address *a, UInt32 known_size, const void *known, UInt32 size, const void *in) {
    return object == SPEAKER && (a->selector == 'nsrt' || a->selector == 'fsiz') ? noErr : UNKNOWN;
}
// The one device never changes: the output unit follows to headphones by itself.
#define NOTHING_CHANGES(name) EX OSStatus name(void) { return noErr; }
NOTHING_CHANGES(ZudioObjectAddPropertyListener) NOTHING_CHANGES(ZudioObjectRemovePropertyListener)
NOTHING_CHANGES(ZudioObjectAddPropertyListenerBlock) NOTHING_CHANGES(ZudioObjectRemovePropertyListenerBlock)

EX AudioComponent ZudioComponentFindNext(AudioComponent after, const AudioComponentDescription *d) {
    AudioComponentDescription ours = *d;
    if (d->componentType == kAudioUnitType_Output && (d->componentSubType == 'ahal' || d->componentSubType == 'def ' || d->componentSubType == 'sys ')) {
        session();
        ours.componentSubType = kAudioUnitSubType_GenericOutput;
    }
    return AudioComponentFindNext(after, &ours);
}
EX OSStatus ZudioUnitSetProperty(AudioUnit unit, UInt32 what, UInt32 scope, UInt32 element, const void *in, UInt32 size) {
    return what == THIS_DEVICE || what == kAudioOutputUnitProperty_EnableIO || what == 'fsiz' ? noErr : AudioUnitSetProperty(unit, what, scope, element, in, size);
}
EX OSStatus ZudioUnitGetProperty(AudioUnit unit, UInt32 what, UInt32 scope, UInt32 element, void *out, UInt32 *size) {
    if (what == THIS_DEVICE && *size >= 4) { *(UInt32 *)out = SPEAKER; *size = 4; return noErr; }
    if (what == 'fsiz') return ZudioObjectGetPropertyData(SPEAKER, &(Address){'fsiz', 'glob'}, 0, NULL, size, out);
    return AudioUnitGetProperty(unit, what, scope, element, out, size);
}
EX OSStatus ZudioUnitInitialize(AudioUnit unit) {
    AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &stereo, sizeof stereo);
    AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &(UInt32){FRAMES}, 4);
    OSStatus bad = AudioUnitInitialize(unit);
    if (bad) probe_log("sound: a unit was not made ready, %d", (int)bad);
    return bad;
}
EX OSStatus ZudioOutputUnitStart(AudioUnit unit) { return set_playing(unit, true); }
EX OSStatus ZudioOutputUnitStop(AudioUnit unit) { return set_playing(unit, false); }
