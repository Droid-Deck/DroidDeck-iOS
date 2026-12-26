"""Build only FEX's single-instruction x86 decoder with the WASI LLVM toolchain."""
import argparse
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


def between(text, start, end):
    return text[text.index(start):text.index(end, text.index(start))]


def generate(root):
    core = root / 'FEXCore/Source/Interface/Core'
    tables = core / 'X86Tables'
    h = (core / 'Frontend.h').read_text()
    cpp = (core / 'Frontend.cpp').read_text()
    yield """
#include <algorithm>
#include <array>
#include <optional>
#include <tuple>
#include <cstdint>
#include <cstring>
#include <cstdlib>
#include <map>
#include <FEXCore/Core/X86Enums.h>
#define LOGMAN_THROW_A_FMT(cond, ...) do { if (!(cond)) __builtin_trap(); } while(0)
#define LOGMAN_MSG_A_FMT(...) __builtin_trap()
#define FEX_UNREACHABLE __builtin_trap()
#define ERROR_AND_DIE_FMT(...) __builtin_trap()
#define FEXCORE_TELEMETRY_SET(...)
namespace FEXCore::IR { using SHA256Sum = std::array<uint8_t,32>; }
#define FEX_DEFINE_ENUM_FMT_PASSTHROUGH(...)
"""
    yield re.sub(r'^#(?:include <FEXCore/.*|pragma once)$', '', (tables/'X86Tables.h').read_text(), flags=re.M)
    for file in sorted(tables.glob('*.cpp')):
        if file.stem in ('X87Tables','VEXTables'):
            continue
        src = re.sub(r'^#include .*|^ *IR::InstallToTable\(.*;', '', file.read_text(), flags=re.M)
        src = re.sub(r'\bENTRY_', file.stem + '_ENTRY_', src)
        yield re.sub(r'\.OpDispatch = &IR::OpDispatchBuilder::[^}]+', '.OpDispatch = nullptr ', src)
        yield '#undef OPD'
    yield """
namespace FEXCore::Frontend {
using namespace FEXCore::X86Tables;
enum class GuestRelocationType {Rel32, Rel64};
struct Decoder {
  struct {bool Is64BitMode = true;} BlockInfo;
  const std::map<uint32_t,GuestRelocationType>* Relocations = nullptr;
  int32_t CheckRangeExecutable(uint64_t address,uint64_t size) {
    return address>=ExecutableRangeBase && address+size<=ExecutableRangeEnd ? size : 0;
  }
"""
    for start,end in [
        ('enum class DecodedBlockStatus','enum class DataMaskType' if 'enum class DataMaskType' in h else 'struct DecodedBlocks'),
        ('struct DecodedHeader','FEXCore::Core::InternalThreadState* Thread'),
        ('DecodedBlockStatus DecodeInstructionImpl','DecodedBlockStatus DecodeInstruction('),
        ('uint8_t ReadByte();','static constexpr size_t DefaultDecodedBufferSize'),
        ('FEXCore::X86Tables::DecodedInst* DecodedBuffer','Utils::PoolBuffer'),
        ('size_t DecodedSize','IR::OpSize GetGPROpSize'),
        ('static constexpr size_t MAX_INST_SIZE','DecodedBlockInformation BlockInfo'),
        ('using DecodeModRMPtr','const DecodeStream AdjustAddrForSpecialRegion'),
    ]:
        yield between(h,start,end)
    yield '};'
    yield between(cpp,'static uint32_t MapModRMToReg','Decoder::Decoder(')
    yield between(cpp,'uint8_t Decoder::ReadByte()', 'Decoder::DecodedBlockStatus Decoder::DecodeInstruction(uint64_t PC)')
    yield '}'
    yield Path(__file__).with_name('decoder.cpp').read_text()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source',type=Path)
    parser.add_argument('out')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        unit = Path(tmp)/'frontend.cpp'
        unit.write_text('\n'.join(generate(args.source)))
        subprocess.run(['clang++-18','--target=wasm32-wasi','-std=c++20','-O2','-fno-exceptions',
                        '-fno-rtti','-nostartfiles','-Wl,--no-entry','-Wl,--export=decode',
                        '-Wl,--export=buffer','-I'+str(args.source/'FEXCore/include'),str(unit),
                        '-o',args.out], check=True)
        shutil.copyfile(args.source/'LICENSE', args.out+'.LICENSE')
