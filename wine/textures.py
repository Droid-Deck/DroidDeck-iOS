"""The compressed textures of PC games (textures.h), at the one place where all of Direct3D 9 to 12 gives a texture its contents. The Windows side is told that
Metal has these formats, so it does what it does on a Mac. Called from changes.py."""

FUNCTIONS = r"""
/* droiddeck: textures.py */
#include <dispatch/dispatch.h>
#include <objc/runtime.h>
#include <os/lock.h>
#define BCDEC "/ours/out/bcdec.h"
#include "/ours/textures.h"

static const char bc_key;

static int bc_kind_of(enum WMTPixelFormat format) {
  switch ((enum WMTPixelFormat)ORIGINAL_FORMAT(format)) {
  case WMTPixelFormatBC1_RGBA: case WMTPixelFormatBC1_RGBA_sRGB: return 1;
  case WMTPixelFormatBC2_RGBA: case WMTPixelFormatBC2_RGBA_sRGB: return 2;
  case WMTPixelFormatBC3_RGBA: case WMTPixelFormatBC3_RGBA_sRGB: return 3;
  case WMTPixelFormatBC4_RUnorm: return 4;
  case WMTPixelFormatBC4_RSnorm: return 14;
  case WMTPixelFormatBC5_RGUnorm: return 5;
  case WMTPixelFormatBC5_RGSnorm: return 15;
  case WMTPixelFormatBC6H_RGBUfloat: return 6;
  case WMTPixelFormatBC6H_RGBFloat: return 16;
  case WMTPixelFormatBC7_RGBAUnorm: case WMTPixelFormatBC7_RGBAUnorm_sRGB: return 7;
  default: return 0;
  }
}

/* A texture remembers what its contents come as. */
static id<MTLTexture> bc_remember(id<MTLTexture> texture, enum WMTPixelFormat format) {
  int kind = bc_kind_of(format);
  if (texture && kind && !query_bc_support())
    objc_setAssociatedObject(texture, &bc_key, @(kind), OBJC_ASSOCIATION_RETAIN);
  return texture;
}

/* Metal has ASTC for flat pictures only. */
static MTLPixelFormat bc_format(enum WMTPixelFormat format, bool volume) {
  MTLPixelFormat metal = to_metal_pixel_format(format);
  if (volume && metal == MTLPixelFormatASTC_4x4_LDR) return MTLPixelFormatRGBA8Unorm;
  if (volume && metal == MTLPixelFormatASTC_4x4_sRGB) return MTLPixelFormatRGBA8Unorm_sRGB;
  return metal;
}

/* Room for a picture that the GPU is about to read. The command buffer keeps the block for as long as it needs it. */
static id<MTLBuffer> bc_room(id<MTLDevice> device, size_t size, size_t *at) {
  static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
  static id<MTLBuffer> block;
  static size_t used;
  id<MTLBuffer> ret;

  if (size > 1 << 20) {
    *at = 0;
    return [[device newBufferWithLength:size options:MTLResourceStorageModeShared] autorelease];
  }
  os_unfair_lock_lock(&lock);
  used = (used + 255) & ~(size_t)255;
  if (!block || used + size > [block length]) {
    [block release];
    block = [device newBufferWithLength:4 << 20 options:MTLResourceStorageModeShared];
    used = 0;
  }
  *at = used;
  used += size;
  ret = [[block retain] autorelease];
  os_unfair_lock_unlock(&lock);
  return ret;
}

static bool bc_upload(id<MTLBlitCommandEncoder> encoder, struct wmtcmd_blit_copy_from_buffer_to_texture *body) {
  id<MTLTexture> texture = (id<MTLTexture>)body->dst;
  NSNumber *number = objc_getAssociatedObject(texture, &bc_key);
  if (!number) return false;
  @autoreleasepool {
    int kind = [number intValue];
    MTLPixelFormat format = [texture pixelFormat];
    bool astc = format == MTLPixelFormatASTC_4x4_LDR || format == MTLPixelFormatASTC_4x4_sRGB;
    const uint8_t *from = [(id<MTLBuffer>)body->src contents];
    uint32_t width = body->size.width, height = body->size.height, depth = body->size.depth ? body->size.depth : 1;
    size_t pitch = astc ? (width + 3) / 4 * 16 : (size_t)width * bc_texel_size(kind, false), rows = astc ? (height + 3) / 4 : height, at;
    static dispatch_once_t once;

    if (!from) {
      static int said;
      if (said++ < 4) fprintf(stderr, "a BC texture whose contents only the GPU has: left empty\n");
      return true;
    }
    dispatch_once(&once, ^{ textures_tables(); });
    id<MTLBuffer> room = bc_room([texture device], pitch * rows * depth, &at);
    if (!room) return true;
    from += body->src_offset;
    uint8_t *to = (uint8_t *)[room contents] + at;
    /* Large ones on several processors, 64 rows of blocks each */
    size_t strips = (height + 255) / 256;
    size_t from_pitch = body->bytes_per_row, from_image = body->bytes_per_image;
    void (^strip)(size_t) = ^(size_t n) {
      uint32_t top = n % strips * 256, tall = height - top < 256 ? height - top : 256;
      size_t z = n / strips;
      bc_convert(kind, astc, from + z * from_image + top / 4 * from_pitch, from_pitch, to + z * pitch * rows + (astc ? top / 4 : top) * pitch, pitch,
                 width, tall);
    };
    if (strips * depth > 1 && width >= 256) dispatch_apply(strips * depth, DISPATCH_APPLY_AUTO, strip);
    else for (size_t n = 0; n < strips * depth; n++) strip(n);
    [encoder copyFromBuffer:room
               sourceOffset:at
          sourceBytesPerRow:pitch
        sourceBytesPerImage:pitch * rows
                 sourceSize:MTLSizeMake(width, height, depth)
                  toTexture:texture
           destinationSlice:body->slice
           destinationLevel:body->level
          destinationOrigin:MTLOriginMake(body->origin.x, body->origin.y, body->origin.z)];
  }
  return true;
}
"""


def apply(swap):
    # Direct3D 9 frees its own copy of a texture and reads it back when it is needed. It must not where the texture is no longer what the game gave.
    swap("dxmt/src/d3d9/d3d9_device.cpp", [
        ("    if (!m_bcSupported && (IsCompressedFormat", "    if (!m_metalDevice.supportsFamily(WMTGPUFamilyApple9) && (IsCompressedFormat"),
    ])
    swap("dxmt/src/winemetal/unix/winemetal_unix.c", [
        ("""  case WMTPixelFormatBC1_RGBA:
  case WMTPixelFormatBC2_RGBA:
  case WMTPixelFormatBC3_RGBA:
  case WMTPixelFormatBC7_RGBAUnorm:
    return WMTPixelFormatRGBA8Unorm;
""", """  case WMTPixelFormatBC1_RGBA:
  case WMTPixelFormatBC2_RGBA:
  case WMTPixelFormatBC3_RGBA:
  case WMTPixelFormatBC7_RGBAUnorm:
    return WMTPixelFormatASTC_4x4_LDR;
"""),
        ("""  case WMTPixelFormatBC1_RGBA_sRGB:
  case WMTPixelFormatBC2_RGBA_sRGB:
  case WMTPixelFormatBC3_RGBA_sRGB:
  case WMTPixelFormatBC7_RGBAUnorm_sRGB:
    return WMTPixelFormatRGBA8Unorm_sRGB;
""", """  case WMTPixelFormatBC1_RGBA_sRGB:
  case WMTPixelFormatBC2_RGBA_sRGB:
  case WMTPixelFormatBC3_RGBA_sRGB:
  case WMTPixelFormatBC7_RGBAUnorm_sRGB:
    return WMTPixelFormatASTC_4x4_sRGB;
"""),
        ("""/* iOS-Madeira 2026-05-13: When BC textures are remapped to RGBA8 by
 * to_metal_pixel_format,""", FUNCTIONS + """
/* iOS-Madeira 2026-05-13: when BC textures are remapped to RGBA8 by
 * to_metal_pixel_format,"""),
        ("  desc.pixelFormat = to_metal_pixel_format(info->pixel_format);\n",
         "  desc.pixelFormat = bc_format(info->pixel_format, info->type == WMTTextureType3D);\n"),
        ("  id<MTLTexture> ret = [device newTextureWithDescriptor:desc];\n",
         "  id<MTLTexture> ret = bc_remember([device newTextureWithDescriptor:desc], info->pixel_format);\n"),
        ("    id<MTLTexture> t = [(id<MTLHeap>)params->heap newTextureWithDescriptor:desc offset:params->offset];\n",
         "    id<MTLTexture> t = bc_remember([(id<MTLHeap>)params->heap newTextureWithDescriptor:desc offset:params->offset], info->pixel_format);\n"),
        ("      newTextureViewWithPixelFormat:to_metal_pixel_format(params->format)\n",
         "      newTextureViewWithPixelFormat:bc_format(params->format, [texture textureType] == MTLTextureType3D)\n"),
        ("""                            swizzle:to_metal_swizzle(params->swizzle, params->format)];
""", """                            swizzle:to_metal_swizzle(params->swizzle, params->format)];
  bc_remember(ret, params->format);
"""),
        ("""      MTLBlitOption plane = b2t_plane_option(dst, body->reserved[0]);
""", """      MTLBlitOption plane = b2t_plane_option(dst, body->reserved[0]);
      if (bc_upload(encoder, body)) break;
"""),
        ("  params->ret = [(id<MTLDevice>)params->handle supportsBCTextureCompression];\n",
         "  params->ret = 1; /* textures.py */\n"),
    ])
