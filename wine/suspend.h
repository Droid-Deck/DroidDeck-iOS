/* Suspending a thread of a 64-bit program as Proton does (usr1_handler in dlls/ntdll/unix/signal_arm64.c). A signal cannot be sent to one thread here, so the
 * server halts it for a moment, and does for it what the handler would have done:
 *  - in translated code: FEX's doorbell. The thread stops at the next block of code and tells its registers itself.
 *  - in a system call: its registers are those it called with. The doorbell stops it before the program's own code goes on.
 *  - in a library's native code: its registers are the program's. It stays halted; it can have no lock of the system there. */

#define EC_TEB_PENDING 0x2f0  /* ntdll_thread_data.cpu_data[0]: what Proton has as suspend_pending, or one of these */
#define EC_TELLING 2  /* about to tell its registers */
#define EC_LEAVING 3  /* has told them, and does not have them back yet: where Proton blocks the signal */
#define EC_TEB_AREA    0x1788 /* TEB.ChpeV2CpuAreaInfo */

struct ec_area { unsigned char in_simulation, in_callback; unsigned char other[30]; uint64_t doorbell; };

static int ec_put( uint64_t at, unsigned int value )
{
    return !mach_vm_write( mach_task_self(), at, (vm_offset_t)&value, sizeof(value) );
}

static int ec_area_of( struct thread *thread, struct ec_area *area )
{
    uint64_t at = 0;
    return thread->teb && ios_safe_read( thread->teb + EC_TEB_AREA, &at, sizeof(at) ) && at && ios_safe_read( at, area, sizeof(*area) );
}

/* have the thread stop when it next comes to code of the program */
void ios_ec_ring( struct thread *thread )
{
    struct ec_area area;

    if (!ec_area_of( thread, &area ) || !area.doorbell) return;
    ec_put( thread->teb + EC_TEB_PENDING, 1 );
    ec_put( area.doorbell, ~0u );
}

/* it need not stop any more, unless it is about to */
void ios_ec_unring( struct thread *thread )
{
    mach_msg_type_name_t type;
    mach_port_t port;
    struct ec_area area;
    unsigned int bell = 0;

    if (thread->unix_pid == -1 || thread->unix_tid == (unsigned int)-1) return;
    if (mach_port_extract_right( mach_task_self(), thread->unix_tid, MACH_MSG_TYPE_COPY_SEND, &port, &type )) return;
    if (!thread_suspend( port ))
    {
        if (ec_area_of( thread, &area ) && area.doorbell && !area.in_simulation && !area.in_callback &&
            ios_safe_read( area.doorbell, &bell, sizeof(bell) ) && bell)
        {
            ec_put( area.doorbell, 0 );
            ec_put( thread->teb + EC_TEB_PENDING, 0 );
        }
        thread_resume( port );
    }
    mach_port_deallocate( mach_task_self(), port );
}

/* the server has its registers */
void ios_ec_told( struct thread *thread )
{
    unsigned int pending = 0;

    if (thread->teb && ios_safe_read( thread->teb + EC_TEB_PENDING, &pending, sizeof(pending) ) && pending == EC_TELLING)
        ec_put( thread->teb + EC_TEB_PENDING, EC_LEAVING );
}

/* 0: there is no such thread, 1: it will tell its registers, 2: these are its registers */
int ios_ec_stop( struct thread *thread, struct context_data *regs, int lasting )
{
    extern uint64_t ios_jit_reverse_translate( uint64_t addr, uint64_t *module_base );
    mach_msg_type_name_t type;
    mach_port_t port;
    int tries, answer = 0;

    if (thread->unix_pid == -1 || thread->unix_tid == (unsigned int)-1) return 0;
    if (mach_port_extract_right( mach_task_self(), thread->unix_tid, MACH_MSG_TYPE_COPY_SEND, &port, &type )) return 0;
    for (tries = 0; !answer; tries++)
    {
        arm_thread_state64_t state;
        mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
        struct ec_area area;
        uint64_t frame = 0, stack = 0, pc;
        unsigned char f[IOS_SCF_SIZE];
        unsigned int pending = 0, bell = 0;
        int inside;

        if (thread_suspend( port )) break;
        if (thread_get_state( port, ARM_THREAD_STATE64, (thread_state_t)&state, &count ))
        {
            thread_resume( port );
            break;
        }
        inside = ec_area_of( thread, &area ) && area.doorbell;
        if (inside)
        {
            ios_safe_read( thread->teb + EC_TEB_PENDING, &pending, sizeof(pending) );
            ios_safe_read( area.doorbell, &bell, sizeof(bell) );
        }
        if (pending == EC_LEAVING && tries < 200)
            ;
        else if (pending == EC_TELLING || (pending == 1 && !bell))
            answer = 1;
        else if (inside && (area.in_simulation || area.in_callback))
        {
            ios_ec_ring( thread );
            answer = 1;
        }
        else if (ios_safe_read( thread->teb + IOS_TEB_SYSCALL_FRAME_OFF, &frame, sizeof(frame) ) &&
                 ios_safe_read( thread->teb + IOS_TEB_KERNEL_STACK_OFF, &stack, sizeof(stack) ) &&
                 stack && state.__sp >= stack && state.__sp <= frame && ios_safe_read( frame, f, sizeof(f) ))
        {
            ios_fill_thread_context( thread, regs, NULL );
            memcpy( regs->integer.arm64_regs.x, f, 29 * sizeof(uint64_t) );
            regs->integer.arm64_regs.x[29] = *(uint64_t *)(f + IOS_SCF_FP);
            regs->integer.arm64_regs.x[30] = *(uint64_t *)(f + IOS_SCF_LR);
            regs->ctl.arm64_regs.sp = *(uint64_t *)(f + IOS_SCF_SP);
            regs->ctl.arm64_regs.pc = *(uint64_t *)(f + IOS_SCF_PC);
            regs->ctl.arm64_regs.pstate = *(uint32_t *)(f + IOS_SCF_CPSR);
            if (lasting) ios_ec_ring( thread );
            answer = 2;
        }
        else if (ios_jit_reverse_translate( state.__pc, NULL ) || tries == 200)
        {
            ios_fill_thread_context( thread, regs, NULL );
            if (lasting) ios_ec_ring( thread );
            if (lasting && tries < 200 && !thread->ios_mach_suspended)
            {
                thread->ios_mach_suspended = 1;
                thread_suspend( port );
            }
            answer = 2;
        }
        /* else on its way into or out of a system call or a stop */
        thread_resume( port );
        if (!answer) usleep( 20 );
    }
    mach_port_deallocate( mach_task_self(), port );
    if (answer == 2)
    {
        /* libraries run in a copy */
        uint64_t pc = ios_jit_reverse_translate( regs->ctl.arm64_regs.pc, NULL ), lr = ios_jit_reverse_translate( regs->integer.arm64_regs.x[30], NULL );
        if (pc) regs->ctl.arm64_regs.pc = pc;
        if (lr) regs->integer.arm64_regs.x[30] = lr;
    }
    return answer;
}
