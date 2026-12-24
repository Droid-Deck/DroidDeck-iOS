/* BC6H, the format of skies and light in Unity and Unreal, as the four 16-bit floats that DXMT makes a texture of where Metal has no BC formats.
 * The decoder is bcdec, which make.sh fetches. bc6h.py puts this into DXMT. */
#include <cstdint>
#include <cstring>
#define BCDEC_STATIC
#define BCDEC_IMPLEMENTATION
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#include "/ours/out/bcdec.h"
#pragma clang diagnostic pop

namespace dxmt {

static inline void bc6h_block( const uint8_t *block, uint8_t out[128], bool is_signed )
{
    uint16_t rgb[4 * 4 * 3], to[4 * 4 * 4];

    bcdec_bc6h_half( block, rgb, 4 * 3, is_signed );
    for (int i = 0; i < 16; i++)
    {
        memcpy( to + i * 4, rgb + i * 3, 3 * sizeof(*rgb) );
        to[i * 4 + 3] = 0x3c00;  /* 1.0 */
    }
    memcpy( out, to, sizeof(to) );
}

/* The middle of four texels, for the next smaller level. */
void bc6h_average( const uint8_t *a, const uint8_t *b, const uint8_t *c, const uint8_t *d, uint8_t *out )
{
    const uint8_t *from[4] = { a, b, c, d };
    _Float16 texel[4], to[4];
    float sum[4] = { 0 };

    for (int j = 0; j < 4; j++)
    {
        memcpy( texel, from[j], sizeof(texel) );
        for (int i = 0; i < 4; i++) sum[i] += texel[i];
    }
    for (int i = 0; i < 4; i++) to[i] = (_Float16)(sum[i] / 4);
    memcpy( out, to, sizeof(to) );
}

}
