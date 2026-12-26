#include "Interface/Context/Context.h"
#include "Interface/Core/CPUBackend.h"
#include "Interface/Core/Dispatcher/Dispatcher.h"
#include "Interface/Core/Frontend.h"
#include "Interface/Core/LookupCache.h"
#include "Interface/Core/OpcodeDispatcher.h"
#include "Interface/IR/PassManager.h"
#include <FEXCore/Core/HostFeatures.h>
#include <FEXCore/Debug/InternalThreadState.h>
#include <FEXCore/HLE/SyscallHandler.h>
#include <FEXCore/fextl/sstream.h>
#include <cstdio>
#include <cstring>

namespace {
#include "kernels.h"
struct Image final : FEXCore::HLE::SyscallHandler {
    uintptr_t base, size;
    Image(uintptr_t addr, size_t length) : base(addr), size(length) { OSABI = FEXCore::HLE::SyscallOSABI::OS_GENERIC; }
    uint64_t HandleSyscall(FEXCore::Core::CpuStateFrame*, FEXCore::HLE::SyscallArguments*) override { std::abort(); }
    std::optional<FEXCore::ExecutableFileSectionInfo>
    LookupExecutableFileSection(FEXCore::Core::InternalThreadState*, uint64_t) override { return std::nullopt; }
    FEXCore::HLE::ExecutableRangeInfo QueryGuestExecutableRange(FEXCore::Core::InternalThreadState*, uint64_t pc) override {
        if (pc - base >= size) return {};
        return {base,size,false};
    }
};
}

static const char *lift(unsigned index, const uint8_t *code = nullptr, size_t size = 0, size_t offset = 0, uint32_t va = 0) {
    static const uint8_t *const programs[] = {kernel, variant,
#ifdef PROTON_HELPER
        helper, guest + 0x400,
#endif
    };
    if (!code && index >= std::size(programs)) return nullptr;
    static const bool initialized = [] {
        FEXCore::Config::Initialize();
        FEXCore::Config::Load();
        return true;
    }();
    (void)initialized;
    const auto window = va ? uintptr_t(code) - va : 0;
    FEXCore::Config::Set(FEXCore::Config::CONFIG_IS64BIT_MODE, va ? "0" : "1");
    FEXCore::Config::Set(FEXCore::Config::CONFIG_MULTIBLOCK, va ? "0" : "1");
    FEXCore::Config::Set(FEXCore::Config::CONFIG_GUEST32BASE, std::to_string(window));
    const auto ip = uintptr_t(code ? code + offset : programs[index]) - window;
    Image image{code ? uintptr_t(code) - window : ip & ~uintptr_t(4095), code ? size : 4096};
    FEXCore::HostFeatures features{};
    features.SupportsFlagM = true;
    auto context = fextl::make_unique<FEXCore::Context::ContextImpl>(features);
    if (context->GetGuestBase() != window) return nullptr;
    context->SetSyscallHandler(&image);
    using State = FEXCore::Core::CPUState;
    State::gdt_segment gdt[32]{};
    auto holder = fextl::unique_ptr<FEXCore::Core::InternalThreadState>(
        new FEXCore::Core::InternalThreadState{.CTX=context.get()});
    auto &thread = *holder;
    thread.CurrentFrame->Thread = &thread;
    auto &state = thread.CurrentFrame->State;
    state.segment_arrays[State::SEGMENT_ARRAY_INDEX_GDT] = gdt;
    state.cs_idx = State::DEFAULT_USER_CS << 3;
    gdt[State::DEFAULT_USER_CS].L = !va;
    gdt[State::DEFAULT_USER_CS].D = !!va;
    thread.OpDispatcher = fextl::make_unique<FEXCore::IR::OpDispatchBuilder>(context.get(), &thread);
    thread.OpDispatcher->SetMultiblock(!va);
    thread.FrontendDecoder = fextl::make_unique<FEXCore::Frontend::Decoder>(&thread);
    thread.PassManager = fextl::make_unique<FEXCore::IR::PassManager>();
    auto block = context->GenerateIR(&thread,ip,false,code ? 256 : 64);
    if (!block.IRView || thread.CPUBackend) return nullptr;
    if (index == 2 && (block.TotalInstructions != 9 || block.TotalInstructionsLength != 23)) return nullptr;
    if (index == 3 && (block.TotalInstructions != 42 || block.TotalInstructionsLength != 162)) return nullptr;
    if (code && (!block.TotalInstructions || thread.FrontendDecoder->DecodedMinAddress < image.base ||
                 thread.FrontendDecoder->DecodedMaxAddress > image.base + size)) return nullptr;
    if (index < 2 && (block.TotalInstructions != 14 ||
        block.TotalInstructionsLength != (index ? variant_size : kernel_size))) return nullptr;
    fextl::stringstream out;
    out << "IR-pre 0x" << std::hex << ip << std::dec << ":\n";
    FEXCore::IR::Dump(&out,&*block.IRView);
    static fextl::string result;
    result = out.str();
    return result.c_str();
}

extern "C" __attribute__((visibility("default"))) const char *fex_lift(unsigned index) {
    return lift(index, nullptr);
}

extern "C" __attribute__((visibility("default"))) const char *fex_lift_section(const uint8_t *code, size_t size, size_t offset) {
    if (!code || offset >= size || size > (16u << 20) || uintptr_t(code) > UINTPTR_MAX - size) return nullptr;
    return lift(4, code, size, offset);
}

extern "C" __attribute__((visibility("default"))) const char *fex_lift_x86(const uint8_t *code, size_t size, uint32_t va, uint32_t pc) {
    if (!code || !va || (uintptr_t(code) | va) & 4095 || uintptr_t(code) < va ||
        !size || size > (32u << 20) || size > UINT32_MAX - va || pc < va || pc - va >= size) return nullptr;
    return lift(4, code, size, pc - va, va);
}
#ifdef __APPLE__
// No generated ARM code should ever reach the instruction cache.
extern "C" void __clear_cache(void *, void *) { std::abort(); }
#else
int main(int argc, char **argv) {
    if (argc >= 4 && !strcmp(argv[1], "x86")) {
        alignas(4096) static uint8_t data[32u << 20];
        const size_t size = std::fread(data, 1, sizeof(data), stdin);
        uint32_t va = std::strtoul(argv[2], nullptr, 0);
        for (int i = 3; i < argc; ++i) {
            auto text = fex_lift_x86(data, size, va, std::strtoul(argv[i], nullptr, 0));
            if (!text) return 1;
            std::puts(text);
        }
        return fex_lift(0) ? 0 : 1;
    }
#ifdef PROTON_HELPER
    if (argc >= 3 && !strcmp(argv[1], "section")) {
        alignas(4096) uint8_t page[4096]{};
        size_t size = std::fread(page, 1, sizeof(page), stdin);
        if (fex_lift_section(nullptr, size, 0) || fex_lift_section(page, size, size)) return 1;
        for (int i = 2; i < argc; ++i) {
            auto text = fex_lift_section(page, size, std::strtoul(argv[i], nullptr, 0));
            if (!text) return 1;
            std::puts(text);
        }
        return 0;
    }
#endif
    if (argc == 2) {
        auto text = fex_lift(!strcmp(argv[1],"call") ? 3 : 2);
        if (!text) return 1;
        std::puts(text);
        return 0;
    }
    for (unsigned index : {0u, 1u, 0u, 1u}) {
        const char *result = fex_lift(index);
        if (!result) return 1;
        std::puts(result);
    }
}
#endif
