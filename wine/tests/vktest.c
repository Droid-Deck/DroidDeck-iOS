// What Direct3D 12 games need from the Vulkan driver, drawn and read back: BC textures, geometry shaders, a large
// timestamp pool. Prints "vktest: <name> ok" or "vktest: <name> FAILED ..." and needs no window. Built by build.sh here.
#define VK_NO_PROTOTYPES
#include <vulkan/vulkan.h>
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "shaders.h"

#define CHECK(x) do { VkResult r_ = (x); if (r_) { printf("vktest: %s:%d returned %d\n", __FILE__, __LINE__, r_); exit(1); } } while (0)
#define FUNCTIONS(F) \
    F(EnumeratePhysicalDevices) F(GetPhysicalDeviceProperties) F(GetPhysicalDeviceFeatures) F(GetPhysicalDeviceMemoryProperties) \
    F(CreateDevice) F(GetDeviceQueue) F(CreateBuffer) F(GetBufferMemoryRequirements) F(AllocateMemory) F(BindBufferMemory) \
    F(MapMemory) F(CreateImage) F(GetImageMemoryRequirements) F(BindImageMemory) F(CreateImageView) F(CreateCommandPool) \
    F(AllocateCommandBuffers) F(BeginCommandBuffer) F(EndCommandBuffer) F(QueueSubmit) F(QueueWaitIdle) F(CreateShaderModule) \
    F(CreateDescriptorSetLayout) F(CreatePipelineLayout) F(CreateComputePipelines) F(CreateGraphicsPipelines) \
    F(CreateDescriptorPool) F(AllocateDescriptorSets) F(UpdateDescriptorSets) F(CreateSampler) F(CmdPipelineBarrier) \
    F(CmdCopyBufferToImage) F(CmdCopyImageToBuffer) F(CmdBindPipeline) F(CmdBindDescriptorSets) F(CmdDispatch) \
    F(CmdBeginRendering) F(CmdEndRendering) F(CmdDraw) F(CmdSetViewport) F(CmdSetScissor) F(CreateQueryPool) \
    F(CmdResetQueryPool) F(CmdWriteTimestamp) F(GetQueryPoolResults)
#define DECLARE(n) static PFN_vk##n vk##n;
FUNCTIONS(DECLARE)

static VkDevice device;
static VkQueue queue;
static VkCommandBuffer cmd;
static VkPhysicalDeviceMemoryProperties memory;

static VkDeviceMemory allocate(VkMemoryRequirements need, VkMemoryPropertyFlags want) {
    VkMemoryAllocateInfo a = {VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, 0, need.size, 0};
    while (a.memoryTypeIndex < memory.memoryTypeCount && (!(need.memoryTypeBits >> a.memoryTypeIndex & 1)
           || (memory.memoryTypes[a.memoryTypeIndex].propertyFlags & want) != want)) a.memoryTypeIndex++;
    VkDeviceMemory m;
    CHECK(vkAllocateMemory(device, &a, 0, &m));
    return m;
}

static VkBuffer buffer(VkDeviceSize size, void **mapped) {
    VkBufferCreateInfo c = {VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, 0, 0, size,
        VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT | VK_BUFFER_USAGE_STORAGE_BUFFER_BIT};
    VkBuffer b;
    CHECK(vkCreateBuffer(device, &c, 0, &b));
    VkMemoryRequirements need;
    vkGetBufferMemoryRequirements(device, b, &need);
    VkDeviceMemory m = allocate(need, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
    CHECK(vkBindBufferMemory(device, b, m, 0));
    CHECK(vkMapMemory(device, m, 0, VK_WHOLE_SIZE, 0, mapped));
    memset(*mapped, 0, size);
    return b;
}

static VkImage image(VkFormat format, uint32_t w, uint32_t h, uint32_t layers, VkImageUsageFlags usage, VkImageView *view) {
    VkImageCreateInfo c = {VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, 0, 0, VK_IMAGE_TYPE_2D, format, {w, h, 1}, 1, layers,
        VK_SAMPLE_COUNT_1_BIT, VK_IMAGE_TILING_OPTIMAL, usage};
    VkImage i;
    CHECK(vkCreateImage(device, &c, 0, &i));
    VkMemoryRequirements need;
    vkGetImageMemoryRequirements(device, i, &need);
    CHECK(vkBindImageMemory(device, i, allocate(need, 0), 0));
    VkImageViewCreateInfo v = {VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, 0, 0, i,
        layers > 1 ? VK_IMAGE_VIEW_TYPE_2D_ARRAY : VK_IMAGE_VIEW_TYPE_2D, format, {0}, {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, layers}};
    CHECK(vkCreateImageView(device, &v, 0, view));
    return i;
}

static void begin(void) {
    VkCommandBufferBeginInfo b = {VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
    CHECK(vkBeginCommandBuffer(cmd, &b));
}

static void submit(void) {
    CHECK(vkEndCommandBuffer(cmd));
    VkSubmitInfo s = {VK_STRUCTURE_TYPE_SUBMIT_INFO, 0, 0, 0, 0, 1, &cmd};
    CHECK(vkQueueSubmit(queue, 1, &s, 0));
    CHECK(vkQueueWaitIdle(queue));
}

static void barrier(VkImage i, VkImageLayout from, VkImageLayout to) {
    VkImageMemoryBarrier b = {VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, 0, VK_ACCESS_MEMORY_WRITE_BIT,
        VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT, from, to, VK_QUEUE_FAMILY_IGNORED, VK_QUEUE_FAMILY_IGNORED, i,
        {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, VK_REMAINING_ARRAY_LAYERS}};
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 0, 0, 0, 0, 1, &b);
}

static VkShaderModule module(const uint32_t *code, size_t size) {
    VkShaderModuleCreateInfo c = {VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, 0, 0, size, code};
    VkShaderModule m;
    CHECK(vkCreateShaderModule(device, &c, 0, &m));
    return m;
}

/* One block of the given colour (0 to 255 each), in each BC format */
static void put_bits(uint8_t *block, int *at, unsigned value, int count) {
    for (int i = 0; i < count; i++, (*at)++) block[*at / 8] |= (value >> i & 1) << *at % 8;
}
static void bc_block(VkFormat format, uint8_t *out, const uint8_t c[4]) {
    uint16_t c565 = (c[0] >> 3) << 11 | (c[1] >> 2) << 5 | c[2] >> 3;
    switch (format) {
    case VK_FORMAT_BC1_RGBA_UNORM_BLOCK:
        memset(out, 0, 8); memcpy(out, &c565, 2); memcpy(out + 2, &c565, 2); break;
    case VK_FORMAT_BC3_UNORM_BLOCK:
        memset(out, 0, 16); out[0] = out[1] = c[3]; memcpy(out + 8, &c565, 2); memcpy(out + 10, &c565, 2); break;
    case VK_FORMAT_BC4_UNORM_BLOCK:
        memset(out, 0, 8); out[0] = out[1] = c[0]; break;
    case VK_FORMAT_BC5_UNORM_BLOCK:
        memset(out, 0, 16); out[0] = out[1] = c[0]; out[8] = out[9] = c[1]; break;
    case VK_FORMAT_BC7_UNORM_BLOCK: {
        int at = 0;
        memset(out, 0, 16);
        put_bits(out, &at, 64, 7);                                  /* mode 6: two RGBA ends, 7 bits and one shared low bit */
        for (int k = 0; k < 4; k++) { put_bits(out, &at, c[k] >> 1, 7); put_bits(out, &at, c[k] >> 1, 7); }
        put_bits(out, &at, 3, 2);
        break;
    }
    default: break;
    }
}

static void test_bc(const char *name, VkFormat format, uint32_t block, uint32_t w, uint32_t h, VkPipeline pipeline,
                    VkPipelineLayout layout, VkDescriptorSet set, VkSampler sampler) {
    uint32_t bw = (w + 3) / 4, bh = (h + 3) / 4;
    void *from_map, *to_map;
    VkBuffer from = buffer((VkDeviceSize)bw * bh * block, &from_map), to = buffer((VkDeviceSize)w * h * 16, &to_map);
    VkImageView view;
    VkImage tex = image(format, w, h, 1, VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT, &view);
    VkDescriptorImageInfo ii = {sampler, view, VK_IMAGE_LAYOUT_GENERAL};
    VkDescriptorBufferInfo bi = {to, 0, VK_WHOLE_SIZE};
    VkWriteDescriptorSet wr[2] = {
        {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, 0, set, 0, 0, 1, VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, &ii},
        {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, 0, set, 1, 0, 1, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 0, &bi}};
    vkUpdateDescriptorSets(device, 2, wr, 0, 0);
    begin();
    barrier(tex, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_GENERAL);
    VkBufferImageCopy copy = {0, 0, 0, {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1}, {0, 0, 0}, {w, h, 1}};
    vkCmdCopyBufferToImage(cmd, from, tex, VK_IMAGE_LAYOUT_GENERAL, 1, &copy);
    barrier(tex, VK_IMAGE_LAYOUT_GENERAL, VK_IMAGE_LAYOUT_GENERAL);
    vkCmdBindPipeline(cmd, VK_PIPELINE_BIND_POINT_COMPUTE, pipeline);
    vkCmdBindDescriptorSets(cmd, VK_PIPELINE_BIND_POINT_COMPUTE, layout, 0, 1, &set, 0, 0);
    vkCmdDispatch(cmd, (w + 7) / 8, (h + 7) / 8, 1);
    /* Filled after recording, as a game may: the contents count when the commands are submitted */
    for (uint32_t y = 0; y < bh; y++)
        for (uint32_t x = 0; x < bw; x++) {
            uint8_t c[4] = {(x * 37 + y * 11) % 256, (x * 5 + y * 53) % 256, (x * 29 + y * 17) % 256, 255};
            bc_block(format, (uint8_t *)from_map + ((size_t)y * bw + x) * block, c);
        }
    submit();
    const float *got = to_map;
    float worst = 0;
    for (uint32_t y = 0; y < h; y++)
        for (uint32_t x = 0; x < w; x++) {
            uint32_t bx = x / 4, by = y / 4;
            float want[3] = {((bx * 37 + by * 11) % 256) / 255.f, ((bx * 5 + by * 53) % 256) / 255.f, ((bx * 29 + by * 17) % 256) / 255.f};
            int channels = format == VK_FORMAT_BC4_UNORM_BLOCK ? 1 : format == VK_FORMAT_BC5_UNORM_BLOCK ? 2 : 3;
            for (int k = 0; k < channels; k++) {
                float off = got[((size_t)y * w + x) * 4 + k] - want[k];
                if (off < 0) off = -off;
                if (off > worst) worst = off;
            }
        }
    if (worst < 0.04f) printf("vktest: %s %ux%u ok (worst %.3f)\n", name, w, h, worst);
    else printf("vktest: %s %ux%u FAILED (worst %.3f, first %.2f %.2f %.2f)\n", name, w, h, worst, got[0], got[1], got[2]);
    fflush(stdout);
}

static void test_bc_all(void) {
    VkDescriptorSetLayoutBinding b[2] = {
        {0, VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1, VK_SHADER_STAGE_COMPUTE_BIT},
        {1, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1, VK_SHADER_STAGE_COMPUTE_BIT}};
    VkDescriptorSetLayoutCreateInfo sc = {VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO, 0, 0, 2, b};
    VkDescriptorSetLayout sl;
    CHECK(vkCreateDescriptorSetLayout(device, &sc, 0, &sl));
    VkPipelineLayoutCreateInfo lc = {VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO, 0, 0, 1, &sl};
    VkPipelineLayout layout;
    CHECK(vkCreatePipelineLayout(device, &lc, 0, &layout));
    VkComputePipelineCreateInfo pc = {VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO, 0, 0,
        {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, 0, 0, VK_SHADER_STAGE_COMPUTE_BIT, module(fetch_comp, sizeof fetch_comp), "main"}, layout};
    VkPipeline pipeline;
    CHECK(vkCreateComputePipelines(device, 0, 1, &pc, 0, &pipeline));
    VkDescriptorPoolSize sizes[2] = {{VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1}, {VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1}};
    VkDescriptorPoolCreateInfo dp = {VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, 0, 0, 1, 2, sizes};
    VkDescriptorPool pool;
    CHECK(vkCreateDescriptorPool(device, &dp, 0, &pool));
    VkDescriptorSetAllocateInfo da = {VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, 0, pool, 1, &sl};
    VkDescriptorSet set;
    CHECK(vkAllocateDescriptorSets(device, &da, &set));
    VkSamplerCreateInfo s = {VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO};
    VkSampler sampler;
    CHECK(vkCreateSampler(device, &s, 0, &sampler));
    static const struct { const char *name; VkFormat format; uint32_t block; } f[] = {
        {"bc1", VK_FORMAT_BC1_RGBA_UNORM_BLOCK, 8}, {"bc3", VK_FORMAT_BC3_UNORM_BLOCK, 16}, {"bc4", VK_FORMAT_BC4_UNORM_BLOCK, 8},
        {"bc5", VK_FORMAT_BC5_UNORM_BLOCK, 16}, {"bc7", VK_FORMAT_BC7_UNORM_BLOCK, 16}};
    for (int i = 0; i < 5; i++) {
        test_bc(f[i].name, f[i].format, f[i].block, 18, 10, pipeline, layout, set, sampler);
        test_bc(f[i].name, f[i].format, f[i].block, 512, 1028, pipeline, layout, set, sampler);
    }
}

/* A triangle over the whole target, which the geometry shader sends to both layers in its own colours */
static void test_geometry(void) {
    VkImageView view;
    VkImage target = image(VK_FORMAT_R8G8B8A8_UNORM, 64, 64, 2, VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT, &view);
    void *map;
    VkBuffer out = buffer(64 * 64 * 4 * 2, &map);
    VkPipelineLayoutCreateInfo lc = {VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO};
    VkPipelineLayout layout;
    CHECK(vkCreatePipelineLayout(device, &lc, 0, &layout));
    VkPipelineShaderStageCreateInfo stages[3] = {
        {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, 0, 0, VK_SHADER_STAGE_VERTEX_BIT, module(full_vert, sizeof full_vert), "main"},
        {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, 0, 0, VK_SHADER_STAGE_GEOMETRY_BIT, module(layers_geom, sizeof layers_geom), "main"},
        {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, 0, 0, VK_SHADER_STAGE_FRAGMENT_BIT, module(color_frag, sizeof color_frag), "main"}};
    VkPipelineVertexInputStateCreateInfo vi = {VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO};
    VkPipelineInputAssemblyStateCreateInfo ia = {VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO, 0, 0, VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST};
    VkPipelineViewportStateCreateInfo vp = {VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO, 0, 0, 1, 0, 1};
    VkPipelineRasterizationStateCreateInfo rs = {VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO};
    rs.lineWidth = 1;
    VkPipelineMultisampleStateCreateInfo ms = {VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO, 0, 0, VK_SAMPLE_COUNT_1_BIT};
    VkPipelineColorBlendAttachmentState att = {0};
    att.colorWriteMask = 15;
    VkPipelineColorBlendStateCreateInfo cb = {VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO, 0, 0, 0, 0, 1, &att};
    VkDynamicState dyn[2] = {VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR};
    VkPipelineDynamicStateCreateInfo ds = {VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO, 0, 0, 2, dyn};
    VkFormat format = VK_FORMAT_R8G8B8A8_UNORM;
    VkPipelineRenderingCreateInfo rendering = {VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO, 0, 0, 1, &format};
    VkGraphicsPipelineCreateInfo pc = {VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO, &rendering, 0, 3, stages, &vi, &ia, 0,
        &vp, &rs, &ms, 0, &cb, &ds, layout};
    VkPipeline pipeline;
    VkResult made = vkCreateGraphicsPipelines(device, 0, 1, &pc, 0, &pipeline);
    if (made) { printf("vktest: geometry shader FAILED (pipeline %d)\n", made); return; }
    begin();
    barrier(target, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_GENERAL);
    VkRenderingAttachmentInfo color = {VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO, 0, view, VK_IMAGE_LAYOUT_GENERAL};
    color.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR;
    color.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
    VkRenderingInfo info = {VK_STRUCTURE_TYPE_RENDERING_INFO, 0, 0, {{0, 0}, {64, 64}}, 2, 0, 1, &color};
    vkCmdBeginRendering(cmd, &info);
    vkCmdBindPipeline(cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline);
    VkViewport viewport = {0, 0, 64, 64, 0, 1};
    VkRect2D scissor = {{0, 0}, {64, 64}};
    vkCmdSetViewport(cmd, 0, 1, &viewport);
    vkCmdSetScissor(cmd, 0, 1, &scissor);
    vkCmdDraw(cmd, 3, 1, 0, 0);
    vkCmdEndRendering(cmd);
    barrier(target, VK_IMAGE_LAYOUT_GENERAL, VK_IMAGE_LAYOUT_GENERAL);
    VkBufferImageCopy copy = {0, 0, 0, {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 2}, {0, 0, 0}, {64, 64, 1}};
    vkCmdCopyImageToBuffer(cmd, target, VK_IMAGE_LAYOUT_GENERAL, out, 1, &copy);
    submit();
    const uint32_t *pixel = map;
    uint32_t a = pixel[32 * 64 + 32], b = pixel[64 * 64 + 32 * 64 + 32];
    printf("vktest: geometry shader %s (layer 0 %08x, layer 1 %08x)\n", a == 0xffff0000u && b == 0xff00ff00u ? "ok" : "FAILED", a, b);
    fflush(stdout);
}

static void test_timestamps(void) {
    VkQueryPoolCreateInfo q = {VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, 0, 0, VK_QUERY_TYPE_TIMESTAMP, 12288};
    VkQueryPool pool;
    CHECK(vkCreateQueryPool(device, &q, 0, &pool));
    static const uint32_t at[3] = {10, 5000, 12000};
    begin();
    vkCmdResetQueryPool(cmd, pool, 0, 12288);
    for (int i = 0; i < 3; i++) vkCmdWriteTimestamp(cmd, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, pool, at[i]);
    submit();
    uint64_t t[3] = {0};
    for (int i = 0; i < 3; i++)
        CHECK(vkGetQueryPoolResults(device, pool, at[i], 1, 8, &t[i], 8, VK_QUERY_RESULT_64_BIT | VK_QUERY_RESULT_WAIT_BIT));
    printf("vktest: timestamps %s (%llu %llu %llu)\n", t[0] && t[1] && t[2] ? "ok" : "FAILED",
           (unsigned long long)t[0], (unsigned long long)t[1], (unsigned long long)t[2]);
}

int main(void) {
    HMODULE library = LoadLibraryA("vulkan-1.dll");
    PFN_vkGetInstanceProcAddr get = library ? (PFN_vkGetInstanceProcAddr)(void *)GetProcAddress(library, "vkGetInstanceProcAddr") : 0;
    if (!get) { printf("vktest: no vulkan-1.dll\n"); return 1; }
    VkApplicationInfo app = {VK_STRUCTURE_TYPE_APPLICATION_INFO};
    app.apiVersion = VK_API_VERSION_1_3;
    VkInstanceCreateInfo ic = {VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, 0, 0, &app};
    VkInstance instance;
    CHECK(((PFN_vkCreateInstance)get(0, "vkCreateInstance"))(&ic, 0, &instance));
#define LOAD(n) vk##n = (PFN_vk##n)get(instance, "vk" #n);
    FUNCTIONS(LOAD)
    uint32_t count = 1;
    VkPhysicalDevice gpu;
    vkEnumeratePhysicalDevices(instance, &count, &gpu);
    VkPhysicalDeviceProperties props;
    VkPhysicalDeviceFeatures has;
    vkGetPhysicalDeviceProperties(gpu, &props);
    vkGetPhysicalDeviceFeatures(gpu, &has);
    vkGetPhysicalDeviceMemoryProperties(gpu, &memory);
    printf("vktest: %s, BC %u, geometry %u\n", props.deviceName, has.textureCompressionBC, has.geometryShader);
    float one = 1;
    VkDeviceQueueCreateInfo qc = {VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, 0, 0, 0, 1, &one};
    VkPhysicalDeviceVulkan13Features v13 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
    v13.dynamicRendering = 1;
    VkPhysicalDeviceFeatures want = {0};
    want.textureCompressionBC = has.textureCompressionBC;
    want.geometryShader = has.geometryShader;
    VkDeviceCreateInfo dc = {VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, &v13, 0, 1, &qc, 0, 0, 0, 0, &want};
    CHECK(vkCreateDevice(gpu, &dc, 0, &device));
    vkGetDeviceQueue(device, 0, 0, &queue);
    VkCommandPoolCreateInfo pc = {VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, 0, VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT, 0};
    VkCommandPool pool;
    CHECK(vkCreateCommandPool(device, &pc, 0, &pool));
    VkCommandBufferAllocateInfo ca = {VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, 0, pool, VK_COMMAND_BUFFER_LEVEL_PRIMARY, 1};
    CHECK(vkAllocateCommandBuffers(device, &ca, &cmd));
    fflush(stdout);
    test_bc_all();
    if (has.geometryShader) test_geometry();
    test_timestamps();
    printf("vktest: done\n");
    fflush(stdout);
    return 0;
}
