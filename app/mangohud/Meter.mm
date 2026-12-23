// MangoHud on an iPhone. Its overlay is built from its own source, unchanged (mangohud/build.sh); here is what differs from SteamOS: where the numbers
// come from, and the loop that mangoapp has there, which draws once for each picture that gamescope shows. An iPhone tells no app its temperatures,
// clocks and watts, so the options for these are off.
#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include <ifaddrs.h>
#include <mach/mach.h>
#include <mach/processor_info.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/if_var.h>
#include <objc/runtime.h>
#include <os/lock.h>
#include "prefix.h"
#include "battery.h"
#include "cpu.h"
#include "device.h"
#include "file_utils.h"
#include "gpu.h"
#include "hud_elements.h"
#include "iostats.h"
#include "memory.h"
#include "net.h"
#include "overlay.h"
#include "shell.h"
#include "imgui.h"
#include "implot.h"
#include "imgui_impl_metal.h"
#include "Meter.h"

// ------------------------------------------------------------------------------------------------------------------------------------------- the numbers
// Metal says for each piece of work when it began and ended on the GPU. Pieces overlap.
static std::atomic<bool> measuring;
static os_unfair_lock timing = OS_UNFAIR_LOCK_INIT;
static double worked, worked_until;
static void (*their_commit)(id, SEL);
static void my_commit(id<MTLCommandBuffer> work, SEL s) {
    if (measuring) [work addCompletedHandler:^(id<MTLCommandBuffer> w) {
        os_unfair_lock_lock(&timing);
        double from = MAX(w.GPUStartTime, worked_until);
        if (w.GPUEndTime > from) { worked += w.GPUEndTime - from; worked_until = w.GPUEndTime; }
        os_unfair_lock_unlock(&timing);
    }];
    their_commit(work, s);
}
static double gpu_load(void) {
    static double when;
    double now = CACurrentMediaTime(), seconds = now - when;
    when = now;
    os_unfair_lock_lock(&timing);
    double is = seconds < 5 ? MIN(worked / seconds, 1) : 0;
    worked = 0;
    os_unfair_lock_unlock(&timing);
    return is;
}
static void watch_gpu(id<MTLDevice> device) {
    Class c = object_getClass([[device newCommandQueue] commandBuffer]);
    Method m = class_getInstanceMethod(c, @selector(commit));
    if (!m || their_commit) return;
    their_commit = (void (*)(id, SEL))method_getImplementation(m);
    if (!class_addMethod(c, @selector(commit), (IMP)my_commit, method_getTypeEncoding(m))) method_setImplementation(m, (IMP)my_commit);
}

CPUStats cpuStats;
CPUStats::CPUStats() {}
CPUStats::~CPUStats() {}
bool CPUStats::Init() { return m_inited = true; }
bool CPUStats::GetCpuFile() { return false; }
bool CPUStats::UpdateCoreMhz() { return false; }
bool CPUStats::UpdateCpuTemp() { return false; }
bool CPUStats::UpdateCpuPower() { return false; }
bool CPUStats::UpdatePlatformFanSpeed() { return false; }
bool CPUStats::UpdateCPUData() {
    processor_info_array_t info;
    mach_msg_type_number_t n;
    natural_t cores;
    if (host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cores, &info, &n) != KERN_SUCCESS) return false;
    if (m_cpuData.size() != cores) { m_cpuData.assign(cores, CPUData{}); for (natural_t i = 0; i < cores; i++) m_cpuData[i].cpu_id = i; }
    float sum = 0, most = 0;
    for (natural_t i = 0; i < cores; i++) {
        auto t = (const uint32_t *)info + CPU_STATE_MAX * i;
        unsigned long long idle = t[CPU_STATE_IDLE], all = idle + t[CPU_STATE_USER] + t[CPU_STATE_SYSTEM] + t[CPU_STATE_NICE];
        CPUData &c = m_cpuData[i];
        if (all > c.totalTime) c.percent = 100.f * ((all - c.totalTime) - (idle - c.idleTime)) / (all - c.totalTime);
        c.totalTime = all; c.idleTime = idle;
        sum += c.percent; most = MAX(most, c.percent);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)info, n * sizeof *info);
    m_cpuDataTotal.percent = sum / cores;
    m_cpuDataTotal.max_core_load = most;
    // Once in each round: the hardware's numbers are read one after the other
    if (auto gpu = gpus ? gpus->active_gpu() : nullptr) {
        gpu->metrics.load = (int)lround(gpu_load() * 100);
        static id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        gpu->metrics.sys_vram_used = (float)device.currentAllocatedSize / (1 << 30);
    }
    return m_updatedCPUs = true;
}

float memused, memmax, swapused;
int mem_temp;
uint64_t proc_mem_resident, proc_mem_shared, proc_mem_virt, cgroup_mem_used;
void update_mem_temp() {}
void update_procmem() {}
void update_cgroup_mem() {}
void update_meminfo() {
    vm_statistics64_data_t v;
    mach_msg_type_number_t n = HOST_VM_INFO64_COUNT;
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&v, &n) != KERN_SUCCESS) return;
    memused = ((double)v.internal_page_count - v.purgeable_count + v.wire_count + v.compressor_page_count) * vm_page_size / (1 << 30);
    memmax = (double)NSProcessInfo.processInfo.physicalMemory / (1 << 30);
}

BatteryStats Battery_Stats;
static std::atomic<float> battery;
static std::atomic<bool> charging;
void BatteryStats::update() {  // the battery's watts only tell MangoHud whether the plug is in
    batt_count = battery >= 0;
    current_percent = battery * 100;
    current_watt = charging ? 0 : 1;
}

Net::Net() { interfaces.push_back({"Wi-Fi"}); update(); }
void Net::update() {
    uint64_t in = 0, out = 0;
    struct ifaddrs *list;
    if (getifaddrs(&list)) return;
    for (auto i = list; i; i = i->ifa_next)
        if (i->ifa_addr && i->ifa_addr->sa_family == AF_LINK && i->ifa_data && !strcmp(i->ifa_name, "en0")) {
            auto d = (const struct if_data *)i->ifa_data;
            in += d->ifi_ibytes; out += d->ifi_obytes;
        }
    freeifaddrs(list);
    auto &w = interfaces[0];
    auto now = std::chrono::steady_clock::now();
    double s = std::chrono::duration<double>(now - w.previousTime).count();
    bool counts = w.rxBytes && in >= w.rxBytes && out >= w.txBytes && s > 0;
    w.rxBps = counts ? (in - w.rxBytes) / s : 0; w.txBps = counts ? (out - w.txBytes) / s : 0;
    w.rxBytes = in; w.txBytes = out; w.previousTime = now;
}

// What this device has none of. The three drivers are never made: the only GPU here has none of their names.
NVIDIA::NVIDIA(const char *) { abort(); }
struct LegacyFDInfoWrapper::Impl {};
struct LegacyGPUWrapper::Impl {};
LegacyFDInfoWrapper::LegacyFDInfoWrapper(const std::string &) {}
LegacyFDInfoWrapper::~LegacyFDInfoWrapper() {}
LegacyGPUWrapper::LegacyGPUWrapper(const std::string &, const std::string &, const std::string &, uint16_t, uint16_t) {}
LegacyGPUWrapper::~LegacyGPUWrapper() {}
AMDGPU::AMDGPU(std::string, uint32_t, uint32_t, std::string) : fdinfo("") { abort(); }
GPU_fdinfo::GPU_fdinfo(const std::string, const std::string, const std::string, uint32_t, uint32_t) : gpu("", "", "", 0, 0) { abort(); }
iostats g_io_stats;
void getIoStats(iostats &) {}
void device_update(const overlay_params &) {}
void device_info() {}
bool device_found;
int device_count;
std::mutex device_lock;
std::vector<device_batt> device_data;
Shell::Shell() {}
Shell::~Shell() {}
std::string Shell::exec(std::string) { return ""; }
std::unique_ptr<Shell> shell;
int global_control_client = -1;
void control_client_check(int, int &, const std::string &) {}
void control_send(int, const char *, unsigned, const char *, unsigned) {}

// ---------------------------------------------------------------------------------------------------------------------------------------------- the loop
@interface Meter : UIView
@end
@implementation Meter {
    CADisplayLink *_clock;
    id<MTLCommandQueue> _queue;
    overlay_params _params;
    swapchain_stats _stats;
    ImVec2 _window;
    double _last;
    int _preset;
    MeterState _state;
}
+ (Class)layerClass { return CAMetalLayer.class; }
- (instancetype)initWithFrame:(CGRect)f {
    self = [super initWithFrame:f];
    self.userInteractionEnabled = NO;
    self.hidden = YES;
    CAMetalLayer *l = (CAMetalLayer *)self.layer;
    l.device = MTLCreateSystemDefaultDevice();
    l.pixelFormat = MTLPixelFormatBGRA8Unorm;
    l.opaque = NO;
    UIDevice.currentDevice.batteryMonitoringEnabled = YES;
    return self;
}
- (void)begin {
    CAMetalLayer *l = (CAMetalLayer *)self.layer;
    spdlog::set_level(spdlog::level::off);
    watch_gpu(l.device);
    _queue = [l.device newCommandQueue];
    ImGui::CreateContext();
    ImPlot::CreateContext();
    ImGui::GetIO().IniFilename = nullptr;
    ImGui_ImplMetal_Init(l.device);
    for (int i = 0; i < 200; i++) HUDElements.gamescope_debug_app.push_back(0);  // the latency is not known here, and MangoHud leaves it out then
}
- (void)show:(int)preset {
    if (preset == _preset) return;
    _preset = preset;
    self.hidden = !preset;
    measuring = preset > 1;
    [_clock invalidate];
    _clock = nil;
    if (!preset) return;
    if (!_queue) [self begin];
    // Steam writes the same into MangoHud's settings on SteamOS: the preset, and that its sharpness goes from 0 to 5. The rest is what is not known here.
    NSString *text = [NSString stringWithFormat:@"preset=%d,fsr_steam_sharpness=5,mangoapp_steam,cpu_temp=0,gpu_temp=0,cpu_power=0,gpu_power=0,cpu_mhz=0,"
        "gpu_core_clock=0,gpu_mem_clock=0,gpu_voltage=0,gpu_fan=0,gpu_junction_temp=0,gpu_mem_temp=0,ram_temp=0,fan=0,swap=0,battery_watt=0,battery_time=0%s", preset, preset == 4 ? ",core_bars" : ""];
    parse_overlay_config(&_params, text.UTF8String, false);
    if (gpus && gpus->available_gpus.empty()) {
        gpus->available_gpus.push_back(std::make_shared<GPU>("", 0x106b, 0, "", "apple"));
        gpus->available_gpus[0]->is_active = true;
    }
    init_cpu_stats(_params);
    _stats.engine = EngineTypes::GAMESCOPE;
    _stats.engineName = "GAMESCOPE";
    _window = ImVec2(_params.width, _params.height);
    _last = CACurrentMediaTime();
    _clock = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
    [_clock addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)tell:(MeterState)s { _state = s; }
- (void)tick {
    double times[240];
    int n = _state.frames ? _state.frames(times, 240) : 0;
    bool any = false;
    battery = UIDevice.currentDevice.batteryLevel;
    charging = UIDevice.currentDevice.batteryState >= UIDeviceBatteryStateCharging;
    HUDElements.scanout_refresh = _state.refresh;
    HUDElements.g_upscaling = HUDElements.g_upscalerSharpens = _state.sharp;
    HUDElements.g_fsrUpscale = _state.sharp;
    HUDElements.g_upscaler = _state.sharp ? "SGSR" : _state.nearest ? "NEAREST" : "LINEAR";
    HUDElements.g_wantedUpscaler = "SGSR";
    HUDElements.g_fsrSharpness = _state.sharpness;
    for (int i = 0; i < n; i++) if (times[i] > _last) {
        double took = times[i] - _last;
        _last = times[i];
        update_hud_info_with_frametime(_stats, _params, 0, (uint64_t)(took * 1e9));
        HUDElements.gamescope_debug_app.push_back(took * 1000);
        HUDElements.gamescope_debug_app.erase(HUDElements.gamescope_debug_app.begin());
        any = true;
    }
    if (any) [self draw];
}
// mangoapp's render(). The screen is as tall as a Deck's to it, in the pixels of this one.
- (void)draw {
    CAMetalLayer *l = (CAMetalLayer *)self.layer;
    CGSize all = self.superview.bounds.size;
    CGFloat px = UIScreen.mainScreen.nativeScale, w = MIN(all.width, all.height * 16 / 9);
    CGRect f = CGRectMake((all.width - w) / 2, 0, w, all.height);
    if (!CGRectEqualToRect(self.frame, f)) self.frame = f;
    CGSize size = CGSizeMake(round(w * px), round(all.height * px));
    if (!CGSizeEqualToSize(l.drawableSize, size)) l.drawableSize = size;
    ImGuiIO &io = ImGui::GetIO();
    float k = size.height / 800;
    io.DisplaySize = ImVec2(size.width / k, 800);
    io.DisplayFramebufferScale = ImVec2(k, k);
    io.DeltaTime = 1 / 60.f;
    if (HUDElements.colors.update) HUDElements.convert_colors(_params);
    if (_stats.font_params_hash != _params.font_params_hash) { _stats.font_params_hash = _params.font_params_hash; create_fonts(nullptr, _params, _stats); }
    id<CAMetalDrawable> to = [l nextDrawable];
    if (!to) return;
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor new];
    d.colorAttachments[0].texture = to.texture;
    d.colorAttachments[0].loadAction = MTLLoadActionClear;
    d.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    auto params = get_params();
    ImGui_ImplMetal_NewFrame(d);
    ImGui::NewFrame();
    overlay_new_frame(*params);
    position_layer(_stats, *params, _window);
    render_imgui(_stats, *params, _window, true);
    overlay_end_frame();
    ImGui::Render();
    id<MTLCommandBuffer> work = [_queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [work renderCommandEncoderWithDescriptor:d];
    ImGui_ImplMetal_RenderDrawData(ImGui::GetDrawData(), work, e);
    [e endEncoding];
    [work presentDrawable:to];
    [work commit];
}
@end

static Meter *meter;
void meter_start(UIView *on) { [on insertSubview:meter = [[Meter alloc] initWithFrame:CGRectZero] atIndex:0]; }
void meter_show(int preset, MeterState s) { [meter tell:s]; [meter show:preset]; }
