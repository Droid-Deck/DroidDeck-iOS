"""BC6H textures in DXMT for a graphics chip that has no BC formats. Madeira decodes the others and fills this one with grey, so games were lit wrongly.
Kinds 6 and 16 (signed) are ours, beside those that bc_decode_kind has. Called from changes.py."""


def apply(swap):
    swap("dxmt/src/dxmt/dxmt_resource_initializer.hpp", [
        ("int bc_decode_kind(enum WMTPixelFormat f);",
         "int bc_decode_kind(enum WMTPixelFormat f);\nvoid bc6h_average(const uint8_t *a, const uint8_t *b, const uint8_t *c, const uint8_t *d, uint8_t *out);"),
    ])
    swap("dxmt/src/dxmt/dxmt_resource_initializer.cpp", [
        ('#include "dxmt_bcn.hpp"\n', '#include "dxmt_bcn.hpp"\n#include "/ours/bc6h.h"\n'),
        ("  case 5: case 15: return 2;   /* BC5 -> RG8 */\n", "  case 5: case 15: return 2;   /* BC5 -> RG8 */\n  case 6: case 16: return 8;   /* BC6H -> RGBA16F */\n"),
        ("  uint8_t texels[64];\n", "  uint8_t texels[128];\n"),
        ("      case 7:  bcn_bc7_block(b, texels); break;\n",
         "      case 7:  bcn_bc7_block(b, texels); break;\n      case 6:  bc6h_block(b, texels, false); break;\n      case 16: bc6h_block(b, texels, true);  break;\n"),
        ("          for (uint32_t c = 0; c < tsz; c++)\n            o[c] =",
         "          if (tsz == 8) { bc6h_average(t00, t10, t01, t11, o); continue; }\n          for (uint32_t c = 0; c < tsz; c++)\n            o[c] ="),
        ("  case WMTPixelFormatBC7_RGBAUnorm: case WMTPixelFormatBC7_RGBAUnorm_sRGB: return 7;\n",
         "  case WMTPixelFormatBC7_RGBAUnorm: case WMTPixelFormatBC7_RGBAUnorm_sRGB: return 7;\n"
         "  case WMTPixelFormatBC6H_RGBUfloat: return 6;\n  case WMTPixelFormatBC6H_RGBFloat: return 16;\n"),
        ('        "?", "BC1", "BC2", "BC3", "BC4u", "BC5u", "?", "BC7",', '        "BC6Hs", "BC1", "BC2", "BC3", "BC4u", "BC5u", "BC6H", "BC7",'),
    ])
    swap("dxmt/src/d3d11/d3d11_context_impl.cpp", [
        ("      for (uint32_t c = 0; c < tsz; c++) {\n        const uint8_t a = cur[",
         "      if (tsz == 8) {\n"
         "        const uint8_t *r0 = cur + (size_t)y0 * cw * tsz, *r1 = cur + (size_t)y1 * cw * tsz;\n"
         "        bc6h_average(r0 + x0 * tsz, r0 + x1 * tsz, r1 + x0 * tsz, r1 + x1 * tsz, next + ((size_t)y * nw + x) * tsz);\n"
         "        continue;\n"
         "      }\n"
         "      for (uint32_t c = 0; c < tsz; c++) {\n        const uint8_t a = cur["),
    ])
