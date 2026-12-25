// What gamescope does on SteamOS with the picture of a game, by its rules: which refreshes of the display it may use, and how it is made as large as the
// display. The game draws into this layer as into any other. SGSR and RCAS are from gamescope's shaders (Qualcomm, BSD-3; AMD, MIT; see NOTICE.md).
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#include <mach/mach_time.h>
#include <stdatomic.h>
#include "Gamescope.h"

GamescopeWants gamescope_wants = {.sharpness = 4};
static _Atomic uint64_t output;       // the picture on the display, in pixels: width << 32 | height
static _Atomic int refresh = 60;
static _Atomic uint64_t refreshes;    // since the start
static _Atomic double refreshed;      // when the last one was

void gamescope_output(int w, int h) { output = (uint64_t)w << 32 | (uint32_t)h; }
void gamescope_vblank(double at, int hz) {
    uint64_t passed = refreshed ? (uint64_t)MAX(llround((at - refreshed) * hz), 0) : 1;
    refresh = hz; refreshes += passed; refreshed = at;
}
// A display that has one refresh rate shows a new picture at every n-th refresh, so each one is there equally long.
static void wait_for_turn(void) {
    static _Atomic uint64_t last;
    int fps = gamescope_wants.fps, hz = refresh;
    if (fps <= 0 || fps >= hz || !refreshed) return;
    uint64_t every = hz / fps, now = refreshes + (uint64_t)(MAX(CACurrentMediaTime() - refreshed, 0) * hz);
    if (now / every == last) {
        static mach_timebase_info_data_t t;
        if (!t.denom) mach_timebase_info(&t);
        double at = refreshed + ((double)((last + 1) * every) - (double)refreshes) / hz;
        at = MIN(at, CACurrentMediaTime() + 1);
        mach_wait_until((uint64_t)(at * 1e9 * t.denom / t.numer));
        now = (last + 1) * every;
    }
    last = now / every;
}

static double shown[256];
static _Atomic uint32_t shown_count;
int gamescope_frames(double *times, int max) {
    uint32_t n = shown_count;
    int have = MIN(MIN(n, 255), max);
    for (int i = 0; i < have; i++) times[i] = shown[(n - have + i) & 255];
    return have;
}

// How bright the game wants the screen (SetDeviceGammaRamp), which win32u keeps
extern int get_float_gamma_ramp(float *ramp, int *serial);

static NSString *const SHADERS = @R"metal(
#include <metal_stdlib>
using namespace metal;
struct At { float4 position [[position]]; float2 uv; };
vertex At corner(uint i [[vertex_id]]) {
    float2 p = float2(i << 1 & 2, i & 2);
    return {float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1), p};
}
constexpr sampler soft(filter::linear, address::clamp_to_edge);

static float lanczos2(float x) { x = min(x, 4.0f); float a = x - 4, b = x * a - a; return b * a * a; }
static float weight(float dx, float dy, float g, float s) {
    float d2 = dx * dx + dy * dy;
    return lanczos2(d2 * 0.8f + clamp(abs(g) * s, 0.0f, 1.0f) * min(d2 * 0.5f, 1.0f));
}
static float channel(thread const float *w, float4 ud, float4 l, float4 r, float all) {
    float sum = dot(float4(w[0], w[1], w[2], w[3]), ud) + dot(float4(w[4], w[5], w[6], w[7]), l) + dot(float4(w[8], w[9], w[10], w[11]), r);
    return clamp(sum * all, min(min(l.y, l.z), min(r.x, r.w)), max(max(l.y, l.z), max(r.x, r.w)));
}
fragment float4 sgsr(At in [[stage_in]], texture2d<float> t [[texture(0)]]) {
    float4 color = t.sample(soft, in.uv, level(0));
    float2 size = float2(t.get_width(), t.get_height()), one = 1 / size, c = in.uv * size + float2(-0.5, 0.5), whole = floor(c), at = whole * one, p = c - whole;
    float4 l = t.gather(soft, at, int2(0), component::y);
    if (abs(l.z - l.y) + abs(color.g - l.y) + abs(color.g - l.z) > 8.0f / 255) {
        float2 left = at, right = at + float2(2 * one.x, 0), up = at + float2(one.x, -one.y), down = at + float2(one.x, one.y);
        float4 r = t.gather(soft, right, int2(0), component::y);
        float4 ud = float4(t.gather(soft, up, int2(0), component::y).wz, t.gather(soft, down, int2(0), component::y).yx);
        float mean = (l.y + l.z + r.x + r.w) * 0.25f;
        l -= mean; r -= mean; ud -= mean;
        float s = 2.181818f / (dot(abs(l), 1) + dot(abs(r), 1) + dot(abs(ud), 1));
        float w[12] = {
            weight(p.x, p.y + 1, ud.x, s), weight(p.x - 1, p.y + 1, ud.y, s), weight(p.x - 1, p.y - 2, ud.z, s), weight(p.x, p.y - 2, ud.w, s),
            weight(p.x + 1, p.y - 1, l.x, s), weight(p.x, p.y - 1, l.y, s), weight(p.x, p.y, l.z, s), weight(p.x + 1, p.y, l.w, s),
            weight(p.x - 1, p.y - 1, r.x, s), weight(p.x - 2, p.y - 1, r.y, s), weight(p.x - 2, p.y, r.z, s), weight(p.x - 1, p.y, r.w, s)};
        float all = 0;
        for (int i = 0; i < 12; i++) all += w[i];
        all = 1 / all;
        color.g = mean + channel(w, ud, l, r, all);
        l = t.gather(soft, left, int2(0), component::x); r = t.gather(soft, right, int2(0), component::x);
        ud = float4(t.gather(soft, up, int2(0), component::x).wz, t.gather(soft, down, int2(0), component::x).yx);
        color.r = channel(w, ud, l, r, all);
        l = t.gather(soft, left, int2(0), component::z); r = t.gather(soft, right, int2(0), component::z);
        ud = float4(t.gather(soft, up, int2(0), component::z).wz, t.gather(soft, down, int2(0), component::z).yx);
        color.b = channel(w, ud, l, r, all);
    }
    return float4(color.rgb, 1);
}
fragment float4 rcas(At in [[stage_in]], texture2d<float> t [[texture(0)]], constant float &sharpness [[buffer(0)]]) {
    int2 p = int2(in.position.xy), end = int2(t.get_width(), t.get_height()) - 1;
    float3 b = t.read(uint2(clamp(p + int2(0, -1), 0, end))).rgb, d = t.read(uint2(clamp(p + int2(-1, 0), 0, end))).rgb, e = t.read(uint2(clamp(p, 0, end))).rgb;
    float3 f = t.read(uint2(clamp(p + int2(1, 0), 0, end))).rgb, h = t.read(uint2(clamp(p + int2(0, 1), 0, end))).rgb;
    float3 low = min(min(b, d), min(f, h)), high = max(max(b, d), max(f, h));
    float3 down = min(low, e) / max(4 * high, 1e-5f), up = (1 - max(high, e)) / min(4 * low - 4, -1e-5f), k = max(-down, up);
    float lobe = max(-0.1875f, min(max3(k.r, k.g, k.b), 0.0f)) * sharpness;
    return float4((lobe * (b + d + f + h) + e) / (4 * lobe + 1), 1);
}
fragment float4 bright(At in [[stage_in]], texture2d<float> t [[texture(0)]], constant ushort4 *ramp [[buffer(0)]]) {
    float3 c = saturate(t.read(uint2(in.position.xy)).rgb) * 255, part = fract(c);
    uint3 low = uint3(c), high = min(low + 1, 255);
    float3 a = float3(ramp[low.r].r, ramp[low.g].g, ramp[low.b].b), b = float3(ramp[high.r].r, ramp[high.g].g, ramp[high.b].b);
    return float4(mix(a, b, part) / 65535, 1);
}
)metal";

// The same bytes without the conversion from sRGB, as the filters want them. Nothing for the formats of HDR.
static MTLPixelFormat plain(MTLPixelFormat f) {
    switch (f) {
    case MTLPixelFormatBGRA8Unorm: case MTLPixelFormatBGRA8Unorm_sRGB: return MTLPixelFormatBGRA8Unorm;
    case MTLPixelFormatRGB10A2Unorm: case MTLPixelFormatBGR10A2Unorm: return f;
    default: return MTLPixelFormatInvalid;
    }
}

@class GameLayer;
// What the game gets in place of the display's own picture, when that is made from it by a filter
@interface GameFrame : NSObject <CAMetalDrawable>
@property(nonatomic) id<MTLTexture> texture;
@property(nonatomic) GameLayer *layer;
@end

@implementation GameLayer {
    CGSize _size;
    MTLPixelFormat _format;
    bool _filtered, _scaled, _bright;
    uint64_t _output;
    NSMutableArray<id<MTLTexture>> *_free;
    id<MTLTexture> _larger, _brighter;
    id<MTLRenderPipelineState> _sgsr, _rcas, _ramped;
    uint16_t _ramp[256][4];
    int _serial;
    MTLPixelFormat _made;
}
- (void)setDrawableSize:(CGSize)s { _size = s; if (!_filtered) super.drawableSize = s; }
- (CGSize)drawableSize { return _filtered ? _size : super.drawableSize; }
- (void)setPixelFormat:(MTLPixelFormat)f { _format = f; if (!_filtered) super.pixelFormat = f; }
- (MTLPixelFormat)pixelFormat { return _filtered ? _format : super.pixelFormat; }
- (bool)make:(MTLPixelFormat)to {
    if (_made == to) return _rcas != nil;
    _made = to;
    NSError *e = nil;
    id<MTLLibrary> all = [self.device newLibraryWithSource:SHADERS options:nil error:&e];
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [all newFunctionWithName:@"corner"];
    d.colorAttachments[0].pixelFormat = to;
    d.fragmentFunction = [all newFunctionWithName:@"sgsr"];
    _sgsr = d.fragmentFunction ? [self.device newRenderPipelineStateWithDescriptor:d error:&e] : nil;
    d.fragmentFunction = [all newFunctionWithName:@"rcas"];
    _rcas = _sgsr ? [self.device newRenderPipelineStateWithDescriptor:d error:&e] : nil;
    d.fragmentFunction = [all newFunctionWithName:@"bright"];
    _ramped = _rcas ? [self.device newRenderPipelineStateWithDescriptor:d error:&e] : nil;
    if (!_ramped) _rcas = nil;
    if (!_rcas) fprintf(stderr, "gamescope: no filter: %s\n", e.description.UTF8String);
    return _rcas != nil;
}
- (bool)wants_ramp {
    float ramp[256][4];
    int serial;
    if (!get_float_gamma_ramp(ramp[0], &serial)) return false;
    if (serial == _serial) return _bright;
    bool other = false;
    for (int i = 0; i < 256; i++) for (int c = 0; c < 3; c++) {
        _ramp[i][c] = (uint16_t)lroundf(ramp[i][c] * 65535);
        other |= abs(_ramp[i][c] - i * 257) > 257;
    }
    _serial = serial;
    return _bright = other;
}
- (id<CAMetalDrawable>)nextDrawable {
    wait_for_turn();
    uint64_t to = output;
    CGSize large = CGSizeMake(to >> 32, (uint32_t)to), from = self.drawableSize;
    MTLPixelFormat format = plain(self.pixelFormat);
    bool scale = gamescope_wants.filter == 5 && format && from.width > 1 && from.width < large.width * .999 && from.height < large.height * .999;
    bool bright = [self wants_ramp] && format && from.width > 1, filter = (scale || bright) && [self make:format];
    if (filter != _filtered || (filter && (to != _output || scale != _scaled || (!scale && !CGSizeEqualToSize(super.drawableSize, from))))) {
        MTLPixelFormat asked = self.pixelFormat;
        _size = from; _format = asked; _filtered = filter; _output = to; _scaled = scale;
        super.drawableSize = filter && scale ? large : from;
        super.pixelFormat = filter ? format : asked;
        _larger = _brighter = nil;
        if (!filter) @synchronized(self) { _free = nil; }
    }
    if (!filter) return [super nextDrawable];
    GameFrame *f = [GameFrame new];
    f.layer = self;
    @synchronized(self) {
        while (!f.texture && _free.count) {
            id<MTLTexture> t = _free.lastObject;
            [_free removeLastObject];
            if (t.width == (NSUInteger)from.width && t.height == (NSUInteger)from.height && t.pixelFormat == _format) f.texture = t;
        }
    }
    if (!f.texture) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:_format width:from.width height:from.height mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
        d.storageMode = MTLStorageModePrivate;
        f.texture = [self.device newTextureWithDescriptor:d];
    }
    return f.texture ? f : nil;
}
- (void)done:(id<MTLTexture>)t { @synchronized(self) { if (!_free) _free = [NSMutableArray new]; if (_filtered && _free.count < 4) [_free addObject:t]; } }
- (void)draw:(id<MTLTexture>)from to:(id<MTLTexture>)to with:(id<MTLRenderPipelineState>)how in:(id<MTLCommandBuffer>)commands {
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor new];
    d.colorAttachments[0].texture = to;
    d.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:d];
    float sharpness = exp2f(-gamescope_wants.sharpness / 10.f);
    [e setRenderPipelineState:how];
    [e setFragmentTexture:from atIndex:0];
    if (how == _ramped) [e setFragmentBytes:_ramp length:sizeof _ramp atIndex:0];
    else [e setFragmentBytes:&sharpness length:sizeof sharpness atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
}
- (id<MTLTexture>)like:(id<MTLTexture>)size old:(id<MTLTexture>)old as:(MTLPixelFormat)format {
    if (old && old.width == size.width && old.height == size.height && old.pixelFormat == format) return old;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:size.width height:size.height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModePrivate;
    return [self.device newTextureWithDescriptor:d];
}
- (id<CAMetalDrawable>)filter:(GameFrame *)f in:(id<MTLCommandBuffer>)commands {
    if (!_filtered) return nil;  // changed since: this one picture is left out
    id<CAMetalDrawable> to = [super nextDrawable];
    if (!to || plain(to.texture.pixelFormat) != to.texture.pixelFormat || ![self make:to.texture.pixelFormat]) return nil;
    id<MTLTexture> from = [f.texture newTextureViewWithPixelFormat:plain(f.texture.pixelFormat)];
    if (!_scaled) [self draw:from to:to.texture with:_ramped in:commands];
    else {
        _larger = [self like:to.texture old:_larger as:to.texture.pixelFormat];
        if (_bright) {
            _brighter = [self like:from old:_brighter as:to.texture.pixelFormat];
            [self draw:from to:_brighter with:_ramped in:commands];
            from = _brighter;
        }
        [self draw:from to:_larger with:_sgsr in:commands];
        [self draw:_larger to:to.texture with:_rcas in:commands];
    }
    [commands addCompletedHandler:^(id<MTLCommandBuffer> b) { (void)f; }];  // the game's picture is free again after this
    return to;
}
@end

@implementation GameFrame
- (void)dealloc { if (_texture) [_layer done:_texture]; }
- (NSUInteger)drawableID { return 0; }
- (CFTimeInterval)presentedTime { return 0; }
- (void)present {}
- (void)presentAtTime:(CFTimeInterval)t {}
- (void)presentAfterMinimumDuration:(CFTimeInterval)d {}
- (void)addPresentedHandler:(MTLDrawablePresentedHandler)f {}
@end

// Called where a game shows a picture, before Metal is told to: what is shown really, or nothing.
id gamescope_finish(id<MTLCommandBuffer> commands, id<CAMetalDrawable> picture) {
    shown[shown_count & 255] = CACurrentMediaTime();
    shown_count++;
    return [picture isKindOfClass:GameFrame.class] ? [((GameFrame *)picture).layer filter:(GameFrame *)picture in:commands] : picture;
}
