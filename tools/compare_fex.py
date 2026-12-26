"""Compare FEX source trees at the IR handoff without building or patching either one."""
import argparse
import json
import re
from pathlib import Path


def inspect(tree):
    base = tree / "FEXCore/Source/Interface"
    core = (base / "Core/Core.cpp").read_text(encoding="utf-8")
    backend = (base / "Core/CPUBackend.h").read_text(encoding="utf-8")
    schema = json.loads((base / "IR/IR.json").read_text(encoding="utf-8"))
    calls = set(re.findall(r"CPUBackend->(\w+)\([^;]*?&\*IRView", core))
    if len(calls) != 1 or "IREmitter->ViewIR()" not in core:
        raise ValueError(f"Review IR handoff in {tree}")
    method = calls.pop()
    if not re.search(r"virtual\s+CompiledCode\s+" + method + r"\(", backend):
        raise ValueError(f"Review backend return type in {tree}")
    print(f"{tree}: {method}, ARM64 factory={'CreateArm64JITCore' in core}, "
          f"native entry pointers={'uint8_t*> EntryPoints' in backend}")
    return {(group, signature): spec for group, ops in schema["Ops"].items() for signature, spec in ops.items()}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--details", action="store_true")
    args = parser.parse_args()
    before, after = inspect(args.base), inspect(args.candidate)
    common = before.keys() & after.keys()
    for label, keys in [
        ("removed signatures", before.keys() - common),
        ("added signatures", after.keys() - common),
        ("changed definitions", {k for k in common if before[k] != after[k]}),
    ]:
        print(f"{label}: {len(keys)}")
        if args.details:
            for group, signature in sorted(keys):
                print(f"  {group}: {signature}")
