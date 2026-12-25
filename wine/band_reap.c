/* The translator's own memory for 32-bit programs lies in one window, [0x7340000000, 0x7400000000), which all of them share. A program that has
 * ended leaves its part behind, because its address space is ours, and a launcher that runs a row of helpers fills the window. This gives the
 * part of an ended program back once none of its threads can run any more. Included by virtual_ios.c (changes.py). */
#define IOS_BAND_LOW 0x7340000000ull
#define IOS_BAND_HIGH 0x7400000000ull
#define IOS_BAND_BLOCKS 4096
#define IOS_BAND_GRACE_SEC 5
static struct { void *base, *peb; time_t died; } ios_band_blocks[IOS_BAND_BLOCKS];
static pthread_mutex_t ios_band_mutex = PTHREAD_MUTEX_INITIALIZER;

void ios_band_owner_exited( void *peb )
{
    int i;
    pthread_mutex_lock( &ios_band_mutex );
    for (i = 0; i < IOS_BAND_BLOCKS; i++)
        if (ios_band_blocks[i].base && ios_band_blocks[i].peb == peb && !ios_band_blocks[i].died) ios_band_blocks[i].died = time( NULL );
    pthread_mutex_unlock( &ios_band_mutex );
}

static void ios_band_note( void *base, void *peb )
{
    int i;
    pthread_mutex_lock( &ios_band_mutex );
    for (i = 0; i < IOS_BAND_BLOCKS; i++)
    {
        if (ios_band_blocks[i].base) continue;
        ios_band_blocks[i].base = base;
        ios_band_blocks[i].peb = peb;
        ios_band_blocks[i].died = 0;
        break;
    }
    pthread_mutex_unlock( &ios_band_mutex );
}

static int ios_band_forget( void *base, int only_dead )
{
    int i, found = 0;
    pthread_mutex_lock( &ios_band_mutex );
    for (i = 0; i < IOS_BAND_BLOCKS; i++)
    {
        if (ios_band_blocks[i].base != base || (only_dead && !ios_band_blocks[i].died)) continue;
        ios_band_blocks[i].base = NULL;
        found = 1;
    }
    pthread_mutex_unlock( &ios_band_mutex );
    return found;
}

static int ios_band_peb_runs( void *peb )
{
    extern int ios_thread_registry_count(void);
    extern uintptr_t ios_thread_registry_teb(int i);
    extern thread_t ios_thread_registry_mach(int i);
    int i, count = ios_thread_registry_count();

    for (i = 0; i < count; i++)
    {
        uintptr_t teb = ios_thread_registry_teb( i );
        thread_t port = ios_thread_registry_mach( i );
        struct thread_basic_info info;
        mach_msg_type_number_t length = THREAD_BASIC_INFO_COUNT;
        void *of = NULL;
        vm_size_t got = sizeof(of);

        if (!port || !teb || thread_info( port, THREAD_BASIC_INFO, (thread_info_t)&info, &length ) != KERN_SUCCESS) continue;
        if (vm_read_overwrite( mach_task_self(), (vm_address_t)(teb + offsetof(TEB, Peb)), sizeof(of), (vm_address_t)&of, &got ) != KERN_SUCCESS) continue;
        if (of == peb && !info.suspend_count) return 1;  /* a suspended thread of an ended program is held for good */
    }
    return 0;
}

static void ios_band_reap(void)
{
    time_t now = time( NULL );
    void *asked = NULL;
    int i, runs = 0;
    unsigned blocks = 0;
    unsigned long long bytes = 0;

    for (i = 0; i < IOS_BAND_BLOCKS; i++)
    {
        void *base = NULL, *owner;

        pthread_mutex_lock( &ios_band_mutex );
        owner = ios_band_blocks[i].peb;
        if (ios_band_blocks[i].died && now - ios_band_blocks[i].died >= IOS_BAND_GRACE_SEC) base = ios_band_blocks[i].base;
        pthread_mutex_unlock( &ios_band_mutex );
        if (!base) continue;
        if (owner != asked) { asked = owner; runs = ios_band_peb_runs( owner ); }
        if (runs || !ios_band_forget( base, 1 )) continue;
        {
            void *at = base;
            SIZE_T size = 0;
            if (!NtFreeVirtualMemory( NtCurrentProcess(), &at, &size, MEM_RELEASE )) { blocks++; bytes += size; }
        }
    }
    if (blocks) dprintf( 2, "[band-reap] %u blocks, %llu MB of ended 32-bit programs given back\n", blocks, bytes >> 20 );
}

NTSTATUS WINAPI NtAllocateVirtualMemoryEx( HANDLE process, PVOID *ret, SIZE_T *size_ptr, ULONG type, ULONG protect,
                                           MEM_EXTENDED_PARAMETER *parameters, ULONG count )
{
    ULONG_PTR low = 0, high = 0, align = 0;
    ULONG attributes = 0;
    USHORT machine = 0;
    int ours = process == NtCurrentProcess() && (type & MEM_RESERVE) &&
               !get_extended_params( parameters, count, &low, &high, &align, &attributes, &machine ) &&
               low >= IOS_BAND_LOW && high && high < IOS_BAND_HIGH;
    NTSTATUS status;

    if (ours) ios_band_reap();
    status = ios_allocate_ex( process, ret, size_ptr, type, protect, parameters, count );
    if (ours && !status) ios_band_note( *ret, ios_jit_current_peb() );
    return status;
}
