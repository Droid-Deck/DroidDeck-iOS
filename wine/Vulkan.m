// Vulkan for Windows programs, and for Mesa, which makes OpenGL of it: MoltenVK, a part of this library, with its functions looked up here.
// A program that ends leaves its Vulkan objects behind, as on a PC. There the driver frees them with the process. Here the process is the app, so what each
// device was asked for is kept in a list, and freed when the program has ended (Session.m).
#import <Foundation/Foundation.h>
#include <os/lock.h>
#include <stdlib.h>
#include <string.h>
#define VK_USE_PLATFORM_METAL_EXT
#include <vulkan/vulkan.h>

// In the order in which they are destroyed
#define SINGLE(X) X(Framebuffer) X(PipelineCache) X(PipelineLayout) X(DescriptorUpdateTemplate) X(DescriptorPool) X(DescriptorSetLayout) X(ShaderModule) \
    X(Sampler) X(SamplerYcbcrConversion) X(QueryPool) X(Semaphore) X(Fence) X(Event) X(PrivateDataSlot) X(CommandPool) X(BufferView) X(ImageView) X(Buffer) X(Image)
#define ALL(X) X(Pipeline) X(RenderPass) SINGLE(X)
enum {
#define X(T) A_##T,
    ALL(X)
#undef X
    A_Swapchain, A_Memory, KINDS
};
static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
static struct { VkDevice device; CFMutableDictionaryRef made; } devices[16];
static CFMutableDictionaryRef surfaces;  // and the instance of each
static VkInstance instances[16];

static void note(VkDevice device, long kind, void *object, bool made) {
    if (!object) return;
    os_unfair_lock_lock(&lock);
    for (int i = 0; i < 16; i++) if (devices[i].device == device && devices[i].made) {
        if (made) CFDictionarySetValue(devices[i].made, object, (void *)kind);
        else CFDictionaryRemoveValue(devices[i].made, object);
        break;
    }
    os_unfair_lock_unlock(&lock);
}
#define X(T) static VkResult VKAPI_CALL create_##T(VkDevice d, const Vk##T##CreateInfo *info, const VkAllocationCallbacks *a, Vk##T *out) { \
    VkResult r = vkCreate##T(d, info, a, out); if (r == VK_SUCCESS) note(d, A_##T, *out, true); return r; }
SINGLE(X) X(RenderPass)
#undef X
#define X(T) static void VKAPI_CALL destroy_##T(VkDevice d, Vk##T object, const VkAllocationCallbacks *a) { note(d, A_##T, object, false); vkDestroy##T(d, object, a); }
ALL(X)
#undef X
static VkResult VKAPI_CALL create_RenderPass2(VkDevice d, const VkRenderPassCreateInfo2 *info, const VkAllocationCallbacks *a, VkRenderPass *out) {
    VkResult r = vkCreateRenderPass2(d, info, a, out);
    if (r == VK_SUCCESS) note(d, A_RenderPass, *out, true);
    return r;
}
// Some of several can fail, and then the others are there all the same.
static VkResult VKAPI_CALL create_graphics(VkDevice d, VkPipelineCache cache, uint32_t n, const VkGraphicsPipelineCreateInfo *info, const VkAllocationCallbacks *a, VkPipeline *out) {
    memset(out, 0, n * sizeof *out);
    VkResult r = vkCreateGraphicsPipelines(d, cache, n, info, a, out);
    for (uint32_t i = 0; i < n; i++) note(d, A_Pipeline, out[i], true);
    return r;
}
static VkResult VKAPI_CALL create_compute(VkDevice d, VkPipelineCache cache, uint32_t n, const VkComputePipelineCreateInfo *info, const VkAllocationCallbacks *a, VkPipeline *out) {
    memset(out, 0, n * sizeof *out);
    VkResult r = vkCreateComputePipelines(d, cache, n, info, a, out);
    for (uint32_t i = 0; i < n; i++) note(d, A_Pipeline, out[i], true);
    return r;
}
static VkResult VKAPI_CALL create_swapchain(VkDevice d, const VkSwapchainCreateInfoKHR *info, const VkAllocationCallbacks *a, VkSwapchainKHR *out) {
    VkResult r = vkCreateSwapchainKHR(d, info, a, out);
    if (r == VK_SUCCESS) note(d, A_Swapchain, *out, true);
    return r;
}
static void VKAPI_CALL destroy_swapchain(VkDevice d, VkSwapchainKHR object, const VkAllocationCallbacks *a) { note(d, A_Swapchain, object, false); vkDestroySwapchainKHR(d, object, a); }
static VkResult VKAPI_CALL allocate(VkDevice d, const VkMemoryAllocateInfo *info, const VkAllocationCallbacks *a, VkDeviceMemory *out) {
    VkResult r = vkAllocateMemory(d, info, a, out);
    if (r == VK_SUCCESS) note(d, A_Memory, *out, true);
    return r;
}
static void VKAPI_CALL free_memory(VkDevice d, VkDeviceMemory object, const VkAllocationCallbacks *a) { note(d, A_Memory, object, false); vkFreeMemory(d, object, a); }

// The device and what is left of its objects. Returns how many there were.
static int drop_device(VkDevice d) {
    CFMutableDictionaryRef made = NULL;
    os_unfair_lock_lock(&lock);
    for (int i = 0; i < 16; i++) if (devices[i].device == d) { made = devices[i].made; devices[i].device = NULL; devices[i].made = NULL; break; }
    os_unfair_lock_unlock(&lock);
    long n = made ? CFDictionaryGetCount(made) : 0;
    if (n) {
        void **object = malloc(n * sizeof *object), **kind = malloc(n * sizeof *kind);
        CFDictionaryGetKeysAndValues(made, (const void **)object, (const void **)kind);
        for (long k = 0; k < KINDS; k++) for (long i = 0; i < n; i++) if ((long)kind[i] == k) switch (k) {
#define X(T) case A_##T: vkDestroy##T(d, object[i], NULL); break;
            ALL(X)
#undef X
            case A_Swapchain: vkDestroySwapchainKHR(d, object[i], NULL); break;
            case A_Memory: vkFreeMemory(d, object[i], NULL); break;
        }
        free(object); free(kind);
    }
    if (made) CFRelease(made);
    vkDestroyDevice(d, NULL);
    return (int)n;
}
static void VKAPI_CALL destroy_device(VkDevice d, const VkAllocationCallbacks *a) { if (d) drop_device(d); }

static VkResult VKAPI_CALL create_device(VkPhysicalDevice physical, const VkDeviceCreateInfo *info, const VkAllocationCallbacks *a, VkDevice *out) {
    // MoltenVK is not all of Vulkan, and says so with an extension that has to be turned on. Wine does not know it.
    const char *subset = "VK_KHR_portability_subset";
    uint32_t n = info->enabledExtensionCount;
    const char **names = malloc((n + 1) * sizeof *names);
    bool has = false;
    for (uint32_t i = 0; i < n; i++) { names[i] = info->ppEnabledExtensionNames[i]; has |= !strcmp(names[i], subset); }
    if (!has) names[n++] = subset;
    VkDeviceCreateInfo all = *info;
    all.enabledExtensionCount = n; all.ppEnabledExtensionNames = names;
    VkResult r = vkCreateDevice(physical, &all, a, out);
    free(names);
    if (r != VK_SUCCESS) return r;
    os_unfair_lock_lock(&lock);
    for (int i = 0; i < 16; i++) if (!devices[i].device) { devices[i].device = *out; devices[i].made = CFDictionaryCreateMutable(NULL, 0, NULL, NULL); break; }
    os_unfair_lock_unlock(&lock);
    return r;
}
static VkResult VKAPI_CALL create_instance(const VkInstanceCreateInfo *info, const VkAllocationCallbacks *a, VkInstance *out) {
    VkResult r = vkCreateInstance(info, a, out);
    if (r != VK_SUCCESS) return r;
    os_unfair_lock_lock(&lock);
    for (int i = 0; i < 16; i++) if (!instances[i]) { instances[i] = *out; break; }
    os_unfair_lock_unlock(&lock);
    return r;
}
static void VKAPI_CALL destroy_instance(VkInstance instance, const VkAllocationCallbacks *a) {
    os_unfair_lock_lock(&lock);
    for (int i = 0; i < 16; i++) if (instances[i] == instance) instances[i] = NULL;
    os_unfair_lock_unlock(&lock);
    vkDestroyInstance(instance, a);
}
static VkResult VKAPI_CALL create_surface(VkInstance instance, const VkMetalSurfaceCreateInfoEXT *info, const VkAllocationCallbacks *a, VkSurfaceKHR *out) {
    VkResult r = vkCreateMetalSurfaceEXT(instance, info, a, out);
    if (r != VK_SUCCESS) return r;
    os_unfair_lock_lock(&lock);
    if (!surfaces) surfaces = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    CFDictionarySetValue(surfaces, *out, instance);
    os_unfair_lock_unlock(&lock);
    return r;
}
static void VKAPI_CALL destroy_surface(VkInstance instance, VkSurfaceKHR surface, const VkAllocationCallbacks *a) {
    os_unfair_lock_lock(&lock);
    if (surfaces && surface) CFDictionaryRemoveValue(surfaces, surface);
    os_unfair_lock_unlock(&lock);
    vkDestroySurfaceKHR(instance, surface, a);
}

__attribute__((visibility("default"))) PFN_vkVoidFunction VKAPI_CALL vulkan_of_device(VkDevice device, const char *name);
__attribute__((visibility("default"))) PFN_vkVoidFunction VKAPI_CALL vulkan_of_instance(VkInstance instance, const char *name);
static PFN_vkVoidFunction ours(const char *name) {
    static const struct { const char *name; void *function; } table[] = {
#define X(T) { "vkCreate" #T, create_##T },
        SINGLE(X) X(RenderPass) X(RenderPass2)
#undef X
#define X(T) { "vkDestroy" #T, destroy_##T },
        ALL(X)
#undef X
        { "vkCreateGraphicsPipelines", create_graphics }, { "vkCreateComputePipelines", create_compute }, { "vkAllocateMemory", allocate }, { "vkFreeMemory", free_memory },
        { "vkCreateSwapchain", create_swapchain }, { "vkDestroySwapchain", destroy_swapchain }, { "vkCreateMetalSurface", create_surface }, { "vkDestroySurface", destroy_surface },
        { "vkCreateInstance", create_instance }, { "vkDestroyInstance", destroy_instance }, { "vkCreateDevice", create_device }, { "vkDestroyDevice", destroy_device },
        { "vkGetDeviceProcAddr", vulkan_of_device }, { "vkGetInstanceProcAddr", vulkan_of_instance },
    };
    size_t n = strlen(name);
    if (n > 3 && (!strcmp(name + n - 3, "KHR") || !strcmp(name + n - 3, "EXT"))) n -= 3;  // the names from before they became part of Vulkan
    for (size_t i = 0; i < sizeof table / sizeof *table; i++) if (strlen(table[i].name) == n && !strncmp(table[i].name, name, n)) return (PFN_vkVoidFunction)table[i].function;
    return NULL;
}
PFN_vkVoidFunction VKAPI_CALL vulkan_of_device(VkDevice device, const char *name) {
    PFN_vkVoidFunction theirs = vkGetDeviceProcAddr(device, name), mine = theirs ? ours(name) : NULL;
    return mine ? mine : theirs;
}
PFN_vkVoidFunction VKAPI_CALL vulkan_of_instance(VkInstance instance, const char *name) {
    PFN_vkVoidFunction theirs = vkGetInstanceProcAddr(instance, name), mine = theirs ? ours(name) : NULL;
    return mine ? mine : theirs;
}
// Wine's (win32u, vulkan_ios.c)
void *madeira_vulkan_symbol(const char *name) {
    return !strcmp(name, "vkGetInstanceProcAddr") ? (void *)vulkan_of_instance : !strcmp(name, "vkGetDeviceProcAddr") ? (void *)vulkan_of_device : NULL;
}

// When the program's threads are gone. Returns how many objects it had left.
int vulkan_end(void) {
    extern int gpu_lost;  // changes.py
    int n = 0;
    for (int i = 0; i < 16; i++) {
        VkDevice d = devices[i].device;
        if (!d) continue;
        // Work can wait for a signal that the program would have given. It is then left where it is, and so is its device.
        dispatch_semaphore_t idle = dispatch_semaphore_create(0);
        if (!gpu_lost) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ vkDeviceWaitIdle(d); dispatch_semaphore_signal(idle); });
        if (!gpu_lost && dispatch_semaphore_wait(idle, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC))) { NSLog(@"vulkan: the graphics chip still waits for the program"); return n; }
        n += drop_device(d);
    }
    if (surfaces) {
        long count = CFDictionaryGetCount(surfaces);
        void **surface = malloc((count + 1) * sizeof *surface), **instance = malloc((count + 1) * sizeof *instance);
        CFDictionaryGetKeysAndValues(surfaces, (const void **)surface, (const void **)instance);
        for (long i = 0; i < count; i++) vkDestroySurfaceKHR((VkInstance)instance[i], (VkSurfaceKHR)surface[i], NULL);
        free(surface); free(instance); CFRelease(surfaces); surfaces = NULL;
        n += count;
    }
    for (int i = 0; i < 16; i++) if (instances[i]) { vkDestroyInstance(instances[i], NULL); instances[i] = NULL; }
    return n;
}
