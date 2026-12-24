// Part of Mesa's zink_screen.c (changes.py). A Windows program that ends leaves its Vulkan objects behind, as on a PC. There the driver frees them with the
// process. Here the process is the app, so what each device was asked for is kept in lists, and freed when the program has ended (Session.m).
// The variables here get their first values back after that, like all of Mesa's.
#include "util/hash_table.h"

// In the order in which they are destroyed
#define ENDED(X) X(Framebuffer) X(RenderPass) X(Pipeline) X(PipelineCache) X(PipelineLayout) X(DescriptorUpdateTemplate) X(DescriptorPool) X(DescriptorSetLayout) \
   X(ShaderModule) X(Sampler) X(QueryPool) X(Semaphore) X(Fence) X(CommandPool) X(BufferView) X(ImageView) X(Buffer) X(Image)
#define MADE(X) X(Framebuffer) X(RenderPass) X(PipelineCache) X(PipelineLayout) X(DescriptorUpdateTemplate) X(DescriptorPool) X(DescriptorSetLayout) \
   X(ShaderModule) X(Sampler) X(QueryPool) X(Semaphore) X(Fence) X(CommandPool) X(BufferView) X(ImageView) X(Buffer) X(Image)

enum {
#define X(T) END_##T,
   ENDED(X)
#undef X
   END_Memory, END_KINDS
};
static simple_mtx_t end_lock = SIMPLE_MTX_INITIALIZER;
static struct ended_device {
   VkDevice dev;
   struct vk_device_uncompacted_dispatch_table vk;  // MoltenVK's own functions
   struct hash_table *of[END_KINDS];
} ended[8];

static struct ended_device *end_of(VkDevice dev)
{
   for (unsigned i = 0; i < ARRAY_SIZE(ended); i++) if (ended[i].dev == dev) return &ended[i];
   unreachable("a device without its lists");
}
static void end_note(VkDevice dev, int kind, uint64_t handle, bool made)
{
   if (!handle) return;
   simple_mtx_lock(&end_lock);
   struct hash_table *of = end_of(dev)->of[kind];
   if (made) _mesa_hash_table_insert(of, (void *)(uintptr_t)handle, of);
   else _mesa_hash_table_remove_key(of, (void *)(uintptr_t)handle);
   simple_mtx_unlock(&end_lock);
}

#define X(T) \
static VkResult VKAPI_CALL end_create_##T(VkDevice dev, const Vk##T##CreateInfo *info, const VkAllocationCallbacks *a, Vk##T *out) { \
   VkResult result = end_of(dev)->vk.Create##T(dev, info, a, out); \
   if (result == VK_SUCCESS) end_note(dev, END_##T, (uint64_t)*out, true); \
   return result; \
}
MADE(X)
#undef X
#define X(T) \
static void VKAPI_CALL end_destroy_##T(VkDevice dev, Vk##T object, const VkAllocationCallbacks *a) { \
   end_note(dev, END_##T, (uint64_t)object, false); \
   end_of(dev)->vk.Destroy##T(dev, object, a); \
}
ENDED(X)
#undef X
static VkResult VKAPI_CALL end_create_pass(VkDevice dev, const VkRenderPassCreateInfo2 *info, const VkAllocationCallbacks *a, VkRenderPass *out)
{
   VkResult result = end_of(dev)->vk.CreateRenderPass2(dev, info, a, out);
   if (result == VK_SUCCESS) end_note(dev, END_RenderPass, (uint64_t)*out, true);
   return result;
}
static VkResult VKAPI_CALL end_create_graphics(VkDevice dev, VkPipelineCache cache, uint32_t n, const VkGraphicsPipelineCreateInfo *info, const VkAllocationCallbacks *a, VkPipeline *out)
{
   VkResult result = end_of(dev)->vk.CreateGraphicsPipelines(dev, cache, n, info, a, out);
   for (uint32_t i = 0; i < n; i++) if (result == VK_SUCCESS) end_note(dev, END_Pipeline, (uint64_t)out[i], true);
   return result;
}
static VkResult VKAPI_CALL end_create_compute(VkDevice dev, VkPipelineCache cache, uint32_t n, const VkComputePipelineCreateInfo *info, const VkAllocationCallbacks *a, VkPipeline *out)
{
   VkResult result = end_of(dev)->vk.CreateComputePipelines(dev, cache, n, info, a, out);
   for (uint32_t i = 0; i < n; i++) if (result == VK_SUCCESS) end_note(dev, END_Pipeline, (uint64_t)out[i], true);
   return result;
}
static VkResult VKAPI_CALL end_allocate(VkDevice dev, const VkMemoryAllocateInfo *info, const VkAllocationCallbacks *a, VkDeviceMemory *out)
{
   VkResult result = end_of(dev)->vk.AllocateMemory(dev, info, a, out);
   if (result == VK_SUCCESS) end_note(dev, END_Memory, (uint64_t)*out, true);
   return result;
}
static void VKAPI_CALL end_free(VkDevice dev, VkDeviceMemory memory, const VkAllocationCallbacks *a)
{
   end_note(dev, END_Memory, (uint64_t)memory, false);
   end_of(dev)->vk.FreeMemory(dev, memory, a);
}
static void VKAPI_CALL end_destroy_device(VkDevice dev, const VkAllocationCallbacks *a)
{
   struct ended_device *d = end_of(dev);
   d->dev = VK_NULL_HANDLE;
   d->vk.DestroyDevice(dev, a);
}

// Each function of the table that makes or destroys something is replaced.
static PFN_vkDestroyInstance end_destroy_instance;
static void end_watch(struct zink_screen *screen)
{
   VkDevice dev = screen->dev;
   struct vk_device_uncompacted_dispatch_table *vk = &screen->vk.device;
   end_destroy_instance = screen->vk.instance.DestroyInstance;
   simple_mtx_lock(&end_lock);
   struct ended_device *d = NULL;
   bool known = false;
   for (unsigned i = 0; i < ARRAY_SIZE(ended); i++) {
      if (ended[i].dev == dev) { d = &ended[i]; known = true; break; }
      if (!ended[i].dev && !d) d = &ended[i];
   }
   if (d && !known) {
      d->vk = *vk;
      for (int k = 0; k < END_KINDS; k++) d->of[k] = _mesa_pointer_hash_table_create(NULL);
      d->dev = dev;
   }
   simple_mtx_unlock(&end_lock);
   if (!d) return;
#define X(T) vk->Create##T = end_create_##T;
   MADE(X)
#undef X
#define X(T) vk->Destroy##T = end_destroy_##T;
   ENDED(X)
#undef X
   vk->CreateRenderPass2 = end_create_pass;
   vk->CreateGraphicsPipelines =end_create_graphics;
   vk->CreateComputePipelines = end_create_compute;
   vk->AllocateMemory = end_allocate;
   vk->FreeMemory = end_free;
   vk->DestroyDevice = end_destroy_device;
}

// When the program's threads are gone. Returns how many objects it had left.
int vulkan_end(void);
int vulkan_end(void)
{
   extern int gpu_lost;
   int n = 0;
   for (unsigned i = 0; i < ARRAY_SIZE(ended); i++) {
      struct ended_device *d = &ended[i];
      if (!d->dev) continue;
      if (!gpu_lost) d->vk.DeviceWaitIdle(d->dev);
#define X(T) hash_table_foreach(d->of[END_##T], entry) { d->vk.Destroy##T(d->dev, (Vk##T)(uintptr_t)entry->key, NULL); n++; }
      ENDED(X)
#undef X
      hash_table_foreach(d->of[END_Memory], entry) { d->vk.FreeMemory(d->dev, (VkDeviceMemory)(uintptr_t)entry->key, NULL); n++; }
      d->vk.DestroyDevice(d->dev, NULL);
   }
   if (n && instance) end_destroy_instance(instance, NULL);
   return n;
}
