/* The compressed textures of PC games (BC1 to BC7) on a graphics chip that has none of these formats. BC1, BC2, BC3 and BC7 become ASTC, which every
 * iPhone reads: as many bytes as BC3 has, a quarter of what the unpacked picture takes. A block of BC1 is two colours and two bits for each texel, and ASTC has the same, so
 * nothing is searched for and next to nothing is lost. The other formats are unpacked by bcdec, which make.sh fetches. textures.py puts this into DXMT. */
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#define BCDEC_STATIC
#define BCDEC_IMPLEMENTATION
#define BCDEC_BC4BC5_PRECISE  /* with a sign, too */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#include BCDEC
#pragma clang diagnostic pop

/* Three values out of 0, 1 and 2 in five bits, five of them in eight: as the specification of ASTC has them. */
static uint8_t trits_code[243];
/* The nearest of the 48 and the 192 steps that ASTC has for 0 to 255: the low bits, and above them the part out of three. */
static uint8_t step48[256], step192[256];

static int step_value( int step, int bits )  /* what the graphics chip makes of it */
{
    int low = step & ((1 << bits) - 1), part = step >> bits, a = low & 1 ? 0x1ff : 0, b, t;

    if (bits == 4) { int dcb = low >> 1; b = dcb << 6 | dcb; t = part * 22 + b; }
    else { int fedcb = low >> 1; b = fedcb << 4 | fedcb >> 4; t = part * 5 + b; }
    t ^= a;
    return (a & 0x80) | t >> 2;
}

static void textures_tables(void)
{
    for (int code = 255; code >= 0; code--)  /* the smallest code for each five is kept: it has zeros where a shorter row ends */
    {
        int c, t[5];

        if ((code >> 2 & 7) == 7) { c = (code >> 5) << 2 | (code & 3); t[4] = t[3] = 2; }
        else
        {
            c = code & 31;
            if ((code >> 5 & 3) == 3) { t[4] = 2; t[3] = code >> 7; }
            else { t[4] = code >> 7; t[3] = code >> 5 & 3; }
        }
        if ((c & 3) == 3) { t[2] = 2; t[1] = c >> 4; t[0] = (c >> 3 & 1) << 1 | ((c >> 2 & 1) & ~(c >> 3 & 1)); }
        else if ((c >> 2 & 3) == 3) { t[2] = 2; t[1] = 2; t[0] = c & 3; }
        else { t[2] = c >> 4; t[1] = c >> 2 & 3; t[0] = (c >> 1 & 1) << 1 | ((c & 1) & ~(c >> 1 & 1)); }
        trits_code[t[0] + 3 * t[1] + 9 * t[2] + 27 * t[3] + 81 * t[4]] = code;
    }
    for (int v = 0; v < 256; v++)
    {
        int best48 = 1000, best192 = 1000;

        for (int s = 0; s < 192; s++)
        {
            if (s < 48 && abs( step_value( s, 4 ) - v ) < best48) { best48 = abs( step_value( s, 4 ) - v ); step48[v] = s; }
            if (abs( step_value( s, 6 ) - v ) < best192) { best192 = abs( step_value( s, 6 ) - v ); step192[v] = s; }
        }
    }
}

struct bits { uint64_t low, high; int at; };

static inline void put( struct bits *to, uint64_t value, int count )
{
    if (to->at < 64)
    {
        to->low |= value << to->at;
        if (to->at + count > 64) to->high |= value >> (64 - to->at);
    }
    else to->high |= value << (to->at - 64);
    to->at += count;
}

/* <values> values, 6 or 8, of <bits> bits and a part out of three each. */
static void put_steps( struct bits *to, const uint8_t *step, int values, int bits )
{
    static const uint8_t from[5] = { 0, 2, 4, 5, 7 }, count[5] = { 2, 2, 1, 2, 1 };
    int mask = (1 << bits) - 1;

    for (int at = 0; at < values; at += 5)
    {
        int n = at ? values - 5 : 5, sum = 0;

        for (int i = n - 1; i >= 0; i--) sum = sum * 3 + (step[at + i] >> bits);
        for (int i = 0; i < n; i++)
        {
            put( to, step[at + i] & mask, bits );
            put( to, trits_code[sum] >> from[i] & ((1 << count[i]) - 1), count[i] );
        }
    }
}

static inline void rgb565( uint16_t c, uint8_t out[3] )
{
    int r = c >> 11, g = c >> 5 & 63, b = c & 31;
    out[0] = r << 3 | r >> 2; out[1] = g << 2 | g >> 4; out[2] = b << 3 | b >> 2;
}

static inline int apart( const uint8_t *a, const uint8_t *b )
{
    int r = a[0] - b[0], g = a[1] - b[1], c = a[2] - b[2];
    return r * r + g * g + c * c;
}

/* The colours of a block, all with the same alpha: weight[] in four steps from one end to the other. */
static void pack_even( uint8_t *out, uint8_t one[4], uint8_t two[4], uint32_t weights )
{
    struct bits to = { 0 };
    uint8_t *e[2] = { one, two };
    bool alpha = one[3] != 255;

    /* The chip takes a pair whose second colour is the darker one to mean something else. */
    if (one[0] + one[1] + one[2] > two[0] + two[1] + two[2]) { e[0] = two; e[1] = one; weights = ~weights; }
    put( &to, 0x42, 13 );
    put( &to, alpha ? 12 : 8, 4 );
    for (int i = 0; i < (alpha ? 4 : 3); i++) { put( &to, e[0][i], 8 ); put( &to, e[1][i], 8 ); }
    to.high |= (uint64_t)__builtin_bitreverse32( weights ) << 32;
    memcpy( out, &to, 16 );
}

/* Two colours and the one between them. */
static void pack_middle( uint8_t *out, const uint8_t one[4], const uint8_t two[4], uint32_t index )
{
    struct bits to = { 0 };
    uint32_t weights = 0;
    int turn = one[0] + one[1] + one[2] > two[0] + two[1] + two[2];

    for (int at = 0; at < 16; at += 5)
    {
        static const uint8_t step[2][4] = {{ 0, 2, 1 }, { 2, 0, 1 }};
        int sum = 0;
        for (int i = at + 4; i >= at; i--) sum = sum * 3 + (i < 16 ? step[turn][index >> (2 * i) & 3] : 0);
        weights |= (uint32_t)trits_code[sum] << (at / 5 * 8);
    }
    put( &to, 0x51, 13 );
    put( &to, 8, 4 );
    for (int i = 0; i < 3; i++) { put( &to, (turn ? two : one)[i], 8 ); put( &to, (turn ? one : two)[i], 8 ); }
    to.high |= (uint64_t)__builtin_bitreverse32( weights ) << 32;
    memcpy( out, &to, 16 );
}

/* One colour, and alpha in eight steps. */
static void pack_alpha( uint8_t *out, const uint8_t rgb[3], const uint8_t alpha[16], int least, int most )
{
    struct bits to = { 0 };
    uint8_t step[8];
    uint64_t weights = 0;
    int ends[2];

    for (int i = 0; i < 3; i++) step[2 * i] = step[2 * i + 1] = step192[rgb[i]];
    step[6] = step192[least]; step[7] = step192[most];
    ends[0] = step_value( step[6], 6 ); ends[1] = step_value( step[7], 6 );
    for (int i = 0; i < 16; i++)
    {
        int w = ends[1] > ends[0] ? ((alpha[i] - ends[0]) * 14 + (ends[1] - ends[0])) / (2 * (ends[1] - ends[0])) : 0;
        weights |= (uint64_t)(w < 0 ? 0 : w > 7 ? 7 : w) << (3 * i);
    }
    put( &to, 0x53, 13 );
    put( &to, 12, 4 );
    put_steps( &to, step, 8, 6 );
    to.high |= __builtin_bitreverse64( weights );
    memcpy( out, &to, 16 );
}

/* Colours and alpha that have nothing to do with each other, four steps each. */
static void pack_both( uint8_t *out, const uint8_t one[3], const uint8_t two[3], const uint8_t color[16], const uint8_t alpha[16], int least, int most )
{
    struct bits to = { 0 };
    uint8_t step[8];
    uint64_t weights = 0;
    int ends[2], sum[2] = { 0 }, turn;

    for (int i = 0; i < 3; i++)
    {
        step[2 * i] = step48[one[i]]; step[2 * i + 1] = step48[two[i]];
        sum[0] += step_value( step[2 * i], 4 ); sum[1] += step_value( step[2 * i + 1], 4 );
    }
    if ((turn = sum[0] > sum[1])) for (int i = 0; i < 6; i += 2) { uint8_t s = step[i]; step[i] = step[i + 1]; step[i + 1] = s; }
    step[6] = step48[least]; step[7] = step48[most];
    ends[0] = step_value( step[6], 4 ); ends[1] = step_value( step[7], 4 );
    for (int i = 0; i < 16; i++)
    {
        int w = ends[1] > ends[0] ? ((alpha[i] - ends[0]) * 6 + (ends[1] - ends[0])) / (2 * (ends[1] - ends[0])) : 0;
        weights |= (uint64_t)((turn ? 3 - color[i] : color[i]) | (w < 0 ? 0 : w > 3 ? 3 : w) << 2) << (4 * i);
    }
    put( &to, 0x442, 13 );
    put( &to, 12, 4 );
    put_steps( &to, step, 8, 4 );
    to.low |= 3ull << 62;
    to.high = __builtin_bitreverse64( weights );
    memcpy( out, &to, 16 );
}

/* A block of BC1 (alpha: NULL), or the colours of one of BC2 or BC3 with its alpha. */
static void pack_block( uint8_t *out, const uint8_t *block, const uint8_t *alpha )
{
    uint16_t c0 = block[0] | block[1] << 8, c1 = block[2] | block[3] << 8;
    uint32_t index = block[4] | block[5] << 8 | block[6] << 16 | (uint32_t)block[7] << 24;
    uint32_t odd = index & 0x55555555, even = index >> 1 & 0x55555555;
    uint8_t c[4][4] = {{ 0 }}, weight[16], opaque[16];
    int least = 255, most = 0;

    rgb565( c0, c[0] ); rgb565( c1, c[1] );
    c[0][3] = c[1][3] = 255;
    if (alpha) for (int i = 0; i < 16; i++) { if (alpha[i] < least) least = alpha[i]; if (alpha[i] > most) most = alpha[i]; }
    if (alpha || c0 > c1)
    {
        /* c0, c1, a third of the way, two thirds: 0, 3, 1, 2 */
        uint32_t weights = odd << 1 | (odd ^ even);

        if (!alpha || least == most)
        {
            if (alpha) c[0][3] = c[1][3] = least;
            pack_even( out, c[0], c[1], weights );
            return;
        }
        if (c0 == c1 || !index || index == 0x55555555) { pack_alpha( out, c[index == 0x55555555], alpha, least, most ); return; }
        for (int i = 0; i < 16; i++) weight[i] = weights >> (2 * i) & 3;
        pack_both( out, c[0], c[1], weight, alpha, least, most );
        return;
    }
    /* The other kind of BC1: c0, c1, the middle, and black that can be seen through. Three steps have a middle. */
    if (!(odd & even)) { pack_middle( out, c[0], c[1], index ); return; }
    /* With the black there are four colours, not on one line: the pair of them is taken that is nearest to all. */
    for (int i = 0; i < 3; i++) c[2][i] = (c[0][i] + c[1][i] + 1) / 2;
    {
        static const uint8_t from[6] = { 0, 0, 1, 0, 1, 2 }, to[6] = { 1, 2, 2, 3, 3, 3 };
        uint8_t ends[2][3], used[4] = { 0 }, chosen[4] = { 0 };
        uint32_t best = ~0u;

        for (int i = 0; i < 16; i++) used[index >> (2 * i) & 3]++;
        for (int pair = 0; pair < 6 && best; pair++)
        {
            const uint8_t *a = c[from[pair]], *b = c[to[pair]];
            uint8_t at[4][3], nearest[4] = { 0 };
            uint32_t sum = 0;

            for (int w = 0; w < 4; w++) for (int i = 0; i < 3; i++) at[w][i] = (a[i] * (3 - w) + b[i] * w + 1) / 3;
            for (int k = 0; k < 4; k++)
            {
                int least_apart = 1 << 30;
                if (!used[k]) continue;
                for (int w = 0; w < 4; w++) if (apart( c[k], at[w] ) < least_apart) { least_apart = apart( c[k], at[w] ); nearest[k] = w; }
                sum += least_apart * used[k];
            }
            if (sum < best) { best = sum; memcpy( ends[0], a, 3 ); memcpy( ends[1], b, 3 ); memcpy( chosen, nearest, 4 ); }
        }
        for (int i = 0; i < 16; i++)
        {
            int k = index >> (2 * i) & 3;
            weight[i] = chosen[k]; opaque[i] = k == 3 ? 0 : 255;
        }
        if (used[3] < 16) { pack_both( out, ends[0], ends[1], weight, opaque, 0, 255 ); return; }
        memset( c, 0, sizeof c );
        pack_even( out, c[0], c[1], 0 );
    }
}

/* Any sixteen texels, for BC7, which has more kinds of blocks than can be carried over one by one: the line through the colours on which they lie apart most, with
 * 16 steps, or 8 with alpha. <alone> is a channel that goes its own way in the block, or -1; then both have four steps. */
static void pack_fit( uint8_t *out, const uint8_t texel[64], int alone )
{
    struct bits to = { 0 };
    float mean[4] = { 0 }, spread[4][4] = {{ 0 }}, axis[4] = { 0 }, low = 0, high = 0, length = 0;
    uint8_t step[8] = { 0 };
    uint64_t weights = 0;
    int line[4], n = 0, least[4] = { 255, 255, 255, 255 }, most[4] = { 0 }, ends[2][4], sum[2] = { 0 }, widest = 0, bits, levels;
    bool alpha;

    for (int i = 0; i < 64; i++)
    {
        if (texel[i] < least[i & 3]) least[i & 3] = texel[i];
        if (texel[i] > most[i & 3]) most[i & 3] = texel[i];
    }
    if (alone >= 0 && least[alone] == most[alone]) alone = -1;
    alpha = alone >= 0 || least[3] < 255;
    bits = alone >= 0 ? 4 : 6;
    levels = alone >= 0 ? 3 : alpha ? 7 : 15;
    for (int c = 0; c < (alpha ? 4 : 3); c++) if (c != alone) line[n++] = c;

    for (int i = 0; i < 16; i++) for (int c = 0; c < n; c++) mean[c] += texel[4 * i + line[c]] / 16.0f;
    for (int i = 0; i < 16; i++)
    {
        float d[4];
        for (int c = 0; c < n; c++) d[c] = texel[4 * i + line[c]] - mean[c];
        for (int c = 0; c < n; c++) for (int k = 0; k < n; k++) spread[c][k] += d[c] * d[k];
    }
    for (int c = 1; c < n; c++) if (spread[c][c] > spread[widest][widest]) widest = c;
    for (int c = 0; c < n; c++) axis[c] = spread[widest][c];
    for (int turn = 0; turn < 4; turn++)
    {
        float next[4] = { 0 }, largest = 0;
        for (int c = 0; c < n; c++) for (int k = 0; k < n; k++) next[c] += spread[c][k] * axis[k];
        for (int c = 0; c < n; c++) if (__builtin_fabsf( next[c] ) > largest) largest = __builtin_fabsf( next[c] );
        if (largest > 0) for (int c = 0; c < n; c++) axis[c] = next[c] / largest;
    }
    for (int c = 0; c < n; c++) length += axis[c] * axis[c];
    for (int i = 0; i < 16 && length > 0; i++)
    {
        float at = 0;
        for (int c = 0; c < n; c++) at += (texel[4 * i + line[c]] - mean[c]) * axis[c] / length;
        if (at < low) low = at;
        if (at > high) high = at;
    }
    for (int e = 0; e < 2; e++)
    {
        int v[4] = { 0, 0, 0, 255 };
        for (int c = 0; c < n; c++) v[line[c]] = (int)(mean[c] + axis[c] * (e ? high : low) + 0.5f);
        if (alone >= 0) v[alone] = e ? most[alone] : least[alone];
        for (int c = 0; c < 4; c++)
        {
            v[c] = v[c] < 0 ? 0 : v[c] > 255 ? 255 : v[c];
            step[2 * c + e] = (bits == 4 ? step48 : step192)[v[c]];
            ends[e][c] = step_value( step[2 * c + e], bits );
            if (c < 3) sum[e] += ends[e][c];
        }
    }
    if (sum[0] > sum[1]) for (int c = 0; c < 4; c++)
    {
        uint8_t s = step[2 * c];
        int e = ends[0][c];
        step[2 * c] = step[2 * c + 1]; step[2 * c + 1] = s;
        ends[0][c] = ends[1][c]; ends[1][c] = e;
    }
    for (int i = 0, at = 0; i < 16; i++)
    {
        for (int plane = 0; plane < (alone >= 0 ? 2 : 1); plane++)
        {
            int along = 0, all = 0, w;
            for (int c = 0; c < (plane ? 1 : n); c++)
            {
                int k = plane ? alone : line[c], d = ends[1][k] - ends[0][k];
                along += (texel[4 * i + k] - ends[0][k]) * d; all += d * d;
            }
            w = all && along > 0 ? (2 * along * levels + all) / (2 * all) : 0;
            weights |= (uint64_t)(w > levels ? levels : w) << at;
            at += levels == 15 ? 4 : levels == 7 ? 3 : 2;
        }
    }
    put( &to, alone >= 0 ? 0x442 : alpha ? 0x53 : 0x242, 13 );
    put( &to, alpha ? 12 : 8, 4 );
    put_steps( &to, step, alpha ? 8 : 6, bits );
    if (alone >= 0) to.low |= (uint64_t)alone << 62;
    to.high |= __builtin_bitreverse64( weights );
    memcpy( out, &to, 16 );
}

/* What a block is made into, by the number in the format's name (14 and 15: BC4 and BC5 with a sign, 16: BC6H with one). ASTC has blocks too; the size of a texel
 * is 0 for it. */
static inline int bc_block_size( int kind ) { return kind == 1 || kind == 4 || kind == 14 ? 8 : 16; }
static inline int bc_texel_size( int kind, bool astc )
{
    switch (kind)
    {
    case 1: case 2: case 3: case 7: return astc ? 0 : 4;
    case 4: case 14: return 1;
    case 5: case 15: return 2;
    case 6: case 16: return 8;
    default: return 4;
    }
}

static void bc_unpack_block( int kind, const uint8_t *block, uint8_t *out, int pitch )
{
    switch (kind)
    {
    case 1: bcdec_bc1( block, out, pitch ); break;
    case 2: bcdec_bc2( block, out, pitch ); break;
    case 3: bcdec_bc3( block, out, pitch ); break;
    case 4: case 14: bcdec_bc4( block, out, pitch, kind == 14 ); break;
    case 5: case 15: bcdec_bc5( block, out, pitch, kind == 15 ); break;
    case 6: case 16:
    {
        uint16_t rgb[48];
        bcdec_bc6h_half( block, rgb, 12, kind == 16 );
        for (int i = 0; i < 16; i++)
        {
            uint16_t texel[4] = { rgb[3 * i], rgb[3 * i + 1], rgb[3 * i + 2], 0x3c00 };  /* 1.0 */
            memcpy( out + i / 4 * pitch + i % 4 * 8, texel, 8 );
        }
        break;
    }
    default: bcdec_bc7( block, out, pitch ); break;
    }
}

/* A picture of <width> by <height> texels, whose rows of blocks are <from_pitch> bytes apart. */
static void bc_convert( int kind, bool astc, const uint8_t *from, size_t from_pitch, uint8_t *to, size_t to_pitch, uint32_t width, uint32_t height )
{
    int size = bc_block_size( kind ), texel = bc_texel_size( kind, astc );

    for (uint32_t y = 0; y < height; y += 4, from += from_pitch)
    {
        for (uint32_t x = 0; x < width; x += 4)
        {
            const uint8_t *block = from + x / 4 * size;
            uint8_t out[128];

            if (!texel)
            {
                uint8_t *at = to + y / 4 * to_pitch + x / 4 * 16, alpha[16];
                if (kind == 1) { pack_block( at, block, NULL ); continue; }
                if (kind == 7)
                {
                    /* Two of its kinds have a channel with steps of its own: which one is in the first byte. */
                    int alone = (*block & 31) == 16 ? *block >> 5 & 3 : (*block & 63) == 32 ? *block >> 6 : -1;
                    bcdec_bc7( block, out, 16 );
                    pack_fit( at, out, alone < 0 ? -1 : alone ? alone - 1 : 3 );
                    continue;
                }
                if (kind == 2) for (int i = 0; i < 16; i++) alpha[i] = (block[i / 2] >> (i % 2 * 4) & 15) * 17;
                else bcdec_bc4( block, alpha, 4, 0 );
                pack_block( at, block + 8, alpha );
                continue;
            }
            if (x + 4 <= width && y + 4 <= height) { bc_unpack_block( kind, block, to + y * to_pitch + x * texel, (int)to_pitch ); continue; }
            bc_unpack_block( kind, block, out, 4 * texel );
            for (uint32_t row = 0; row < 4 && y + row < height; row++)
                memcpy( to + (y + row) * to_pitch + x * texel, out + row * 4 * texel, (width - x < 4 ? width - x : 4) * texel );
        }
    }
}
