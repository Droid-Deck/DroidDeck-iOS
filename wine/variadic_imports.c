/* Included into Wine's ntdll loader (changes.py), for its ARM64EC build.
 *
 * A call from one of Wine's libraries into another goes through a check of whether the target is ARM64 code, which in Madeira says no to all of them (it says
 * why, at arm64x_check_call) and runs them through the emulator. A function with a variable number of arguments then gets the list of them as its first ones:
 * every program that services.exe started died asking it for the list of services. Windows writes such a target straight into the table that ARM64 code calls
 * through, so that there is nothing to check. This does that for those imports, loading a delayed one's library first (the first call cannot do it: it is the
 * same kind of call), and leaves all others as they were. */

static ULONG_PTR adrp_page( const UINT32 *pc )
{
    INT64 pages = ((*pc >> 29) & 3) | (((*pc >> 5) & 0x7ffff) << 2);
    if (pages & 0x100000) pages -= 0x200000;
    return ((ULONG_PTR)pc & ~(ULONG_PTR)0xfff) + pages * 4096;
}

/* An entry of the table that is not bound yet holds a stub: adrp x11, <slot>; ldr x11, [x11, #]; adrp x10, <thunk>; add x10, x10, #; b <check>. The thunk of
 * a variadic function stores x4 and x5 as its fifth instruction. Returns the slot of such a stub, and 0 for anything else. */
static ULONG_PTR ios_variadic_slot( HMODULE base, SIZE_T image_size, ULONG_PTR entry )
{
    const UINT32 *stub = (const UINT32 *)entry;
    ULONG_PTR slot, thunk, start = (ULONG_PTR)base, end = start + image_size;

    if (entry < start || entry + 16 > end) return 0;
    if ((stub[0] & 0x9f00001f) != 0x9000000b || (stub[1] & 0xffc003ff) != 0xf940016b ||
        (stub[2] & 0x9f00001f) != 0x9000000a || (stub[3] & 0xffc003ff) != 0x9100014a) return 0;
    slot = adrp_page( stub ) + ((stub[1] >> 10) & 0xfff) * 8;
    thunk = adrp_page( stub + 2 ) + ((stub[3] >> 10) & 0xfff);
    if (slot < start || slot + 8 > end || thunk < start || thunk + 20 > end) return 0;
    if (((const UINT32 *)thunk)[4] != 0xa90217e4 /* stp x4, x5, [sp, #0x20] */) return 0;
    return slot;
}

static unsigned int ios_bind_variadic_table( HMODULE base, SIZE_T image_size, ULONG table, ULONG count )
{
    ULONG_PTR *entries = get_rva( base, table ), start = (ULONG_PTR)base, end = start + image_size;
    unsigned int i, bound = 0;

    if (!table || table >= image_size) return 0;
    for (i = 0; i < count; i++)
    {
        ULONG_PTR slot = ios_variadic_slot( base, image_size, entries[i] ), target;
        void *page = &entries[i];
        SIZE_T size = sizeof(entries[i]);
        ULONG protect;

        if (!slot) continue;
        target = *(const ULONG_PTR *)slot;
        if ((target >= start && target < end) || !RtlIsEcCode( target )) continue;  /* not resolved yet, or x64 */
        if (NtProtectVirtualMemory( NtCurrentProcess(), &page, &size, PAGE_READWRITE, &protect )) continue;
        entries[i] = target;
        NtProtectVirtualMemory( NtCurrentProcess(), &page, &size, protect, &protect );
        bound++;
    }
    return bound;
}

static void ios_bind_variadic_imports(void)
{
    LIST_ENTRY *list = &NtCurrentTeb()->Peb->LdrData->InLoadOrderModuleList, *entry;
    static int log_n;

    for (entry = list->Flink; entry != list; entry = entry->Flink)
    {
        LDR_DATA_TABLE_ENTRY *mod = CONTAINING_RECORD( entry, LDR_DATA_TABLE_ENTRY, InLoadOrderLinks );
        HMODULE base = mod->DllBase;
        const IMAGE_ARM64EC_METADATA *metadata = arm64ec_get_module_metadata( base );
        const IMAGE_DELAYLOAD_DESCRIPTOR *desc;
        SIZE_T image_size;
        ULONG size, count = 0;
        unsigned int bound = 0;

        if (!metadata) continue;
        image_size = RtlImageNtHeader( base )->OptionalHeader.SizeOfImage;
        if (RtlImageDirectoryEntryToData( base, TRUE, IMAGE_DIRECTORY_ENTRY_IAT, &size ))
            bound += ios_bind_variadic_table( base, image_size, metadata->AuxiliaryIAT, size / sizeof(ULONG_PTR) );
        if ((desc = RtlImageDirectoryEntryToData( base, TRUE, IMAGE_DIRECTORY_ENTRY_DELAY_IMPORT, &size )))
        {
            ULONG table = metadata->__os_arm64x_helper0;  /* AuxiliaryDelayloadIAT */
            const ULONG_PTR *aux = get_rva( base, table );

            for (; desc->DllNameRVA; desc++)
            {
                const IMAGE_THUNK_DATA *names = get_rva( base, desc->ImportNameTableRVA );
                IMAGE_THUNK_DATA *imports = get_rva( base, desc->ImportAddressTableRVA );
                unsigned int i;

                for (i = 0; names[i].u1.Ordinal; i++, count++)
                {
                    if (!table || !ios_variadic_slot( base, image_size, aux[count] )) continue;
                    if (imports[i].u1.Function < (ULONG_PTR)base || imports[i].u1.Function >= (ULONG_PTR)base + image_size) continue;
                    LdrResolveDelayLoadedAPI( base, desc, ios_delay_fail_hook, NULL, &imports[i], 0 );
                }
                count++;  /* the table's own end */
            }
            bound += ios_bind_variadic_table( base, image_size, table, count );
        }
        if (bound && log_n < 40)
        {
            log_n++;
            ERR( "[ec-variadic] %s: %u imports bound directly\n", debugstr_w( mod->BaseDllName.Buffer ), bound );
        }
    }
}
