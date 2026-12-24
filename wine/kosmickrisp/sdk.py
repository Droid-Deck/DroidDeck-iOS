"""sdk.py <folder>: two things in Apple's iPhone SDK that this build needs otherwise."""
import pathlib, sys

sdk = pathlib.Path(sys.argv[1])
for f in sdk.rglob("*.tbd"):  # lld 19 does not know the newest kind of processor
    if f.is_symlink():
        continue
    s = f.read_text(errors="surrogateescape")
    if "arm64e.x1-ios" in s:
        f.write_text(s.replace(", arm64e.x1-ios", "") if " arm64-ios" in s else s.replace("arm64e.x1-ios", "arm64-ios"), errors="surrogateescape")
(sdk / "usr/include/mach/mach_vm.h").write_text("""// The functions are there on an iPhone; Apple's header for it only leaves them out.
#pragma once
#include <mach/mach_types.h>
#include <mach/vm_types.h>
kern_return_t mach_vm_allocate(vm_map_t, mach_vm_address_t *, mach_vm_size_t, int);
kern_return_t mach_vm_deallocate(vm_map_t, mach_vm_address_t, mach_vm_size_t);
kern_return_t mach_vm_protect(vm_map_t, mach_vm_address_t, mach_vm_size_t, boolean_t, vm_prot_t);
kern_return_t mach_vm_map(vm_map_t, mach_vm_address_t *, mach_vm_size_t, mach_vm_offset_t, int, mem_entry_name_port_t, memory_object_offset_t, boolean_t, vm_prot_t, vm_prot_t, vm_inherit_t);
kern_return_t mach_vm_remap(vm_map_t, mach_vm_address_t *, mach_vm_size_t, mach_vm_offset_t, int, vm_map_t, mach_vm_address_t, boolean_t, vm_prot_t *, vm_prot_t *, vm_inherit_t);
""")
