using namespace FEXCore::Frontend;
static uint8_t input[32];
static uint32_t result[32];
static bool literal(const auto &o) {
    if constexpr (requires { o.IsLiteralPatchable(); })
        return o.IsLiteral() || o.IsLiteralPatchable();
    return o.IsLiteral();
}
static void operand(uint32_t *out, const DecodedOperand &o) {
    // Keep the WebAssembly ABI independent of FEX's private OpType numbering.
    out[0]=o.IsNone()?0:o.IsGPR()?1:o.IsGPRDirect()?2:o.IsGPRIndirect()?3:
           o.IsRIPRelative()?5:literal(o)?7:o.IsSIB()?10:255;
    auto &v=o.Data;
    uint64_t value=0;
    if (o.IsGPR() || o.IsGPRDirect()) {
        out[1]=v.GPR.GPR;
        out[2]=v.GPR.HighBits;
    } else if (o.IsGPRIndirect()) {
        out[1]=v.GPRIndirect.GPR;
        value=v.GPRIndirect.Displacement;
    } else if (o.IsSIB()) {
        out[1]=v.SIB.Base;
        out[2]=v.SIB.Index;
        out[3]=v.SIB.Scale;
        value=v.SIB.Offset;
    } else if (o.IsRIPRelative()) value=v.RIPLiteral.Value;
    else if (literal(o)) value=o.Literal();
    out[4]=value;
    out[5]=value>>32;
}
extern "C" uint8_t *buffer() { return input; }
extern "C" int decode(unsigned size) {
    if (!size || size>15) return 0;
    Decoder d{};
    static constexpr std::array<X86InstInfo,MAX_X87_TABLE_SIZE> empty{};
    d.X87Table=&empty;
    DecodedInst i{};
    d.DecodedBuffer=&i;
    d.InstStream={input,input};
    d.ExecutableRangeBase=uintptr_t(input);
    d.ExecutableRangeEnd=uintptr_t(input)+size;
    if (d.DecodeInstructionImpl(0)!=Decoder::DecodedBlockStatus::SUCCESS || d.HitNonExecutableRange) return 0;
    if (!i.TableInfo || i.TableInfo->Type!=TYPE_INST || !i.InstSize || i.InstSize>size) return 0;
    if (i.Flags & (DecodeFlags::FLAG_LEGACY_PREFIX | DecodeFlags::FLAG_ADDRESS_SIZE |
                   DecodeFlags::FLAG_OPERAND_SIZE | DecodeFlags::FLAG_LOCK |
                   DecodeFlags::FLAG_REP_PREFIX | DecodeFlags::FLAG_REPNE_PREFIX)) return 0;
    memset(result,0,sizeof(result));
    result[0]=i.InstSize;
    result[1]=i.OP;
    result[2]=i.OPRaw;
    result[3]=uintptr_t(i.TableInfo->Name);
    result[4]=DecodeFlags::GetSizeDstFlags(i.Flags);
    result[5]=DecodeFlags::GetSizeSrcFlags(i.Flags);
    result[6]=i.ModRM;
    result[7]=i.Flags;
    operand(result+8,i.Dest);
    for (int n=0;n<3;n++) operand(result+14+6*n,i.Src[n]);
    return uintptr_t(result);
}
