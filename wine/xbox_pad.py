"""Each controller as the two HID devices that Proton makes of it, which Valve's own XInput, DirectInput and Windows.Gaming.Input then read. Games find the one
with IG_ in its name with raw input and DirectInput, and know from that name that XInput has it too. XInput and Windows.Gaming.Input open the one with XI_,
which is in a class of its own, so that no game lists it. In Proton they come from winebus.sys and winexinput.sys, which need more of Windows than runs here;
Madeira's wineserver can be a PlayStation or plain controller in place of XInput (build/wineserver/hidpad_ios.c), and this adds the two. valve.py has the
rest, the names that Proton gives a program for the first. Called from changes.py."""


def apply(swap):
    # Who it is: Steam's virtual controller, or Microsoft's where Proton's script wants that for a game (PROTON_SPOOF_STEAMINPUT_VIDPID, in winebus.sys).
    # Four players have one each, with the number in the name.
    def who(env, vid, pid):
        return "".join(f"""    {{
        {kind}, "{env}{f"-{n}" if n else ""}{more}", 0x{vid.lower()}, 0x{pid.lower()}, 0x0000,
        "HID\\\\VID_{vid}&PID_{pid}&{tag}_0{n}", "0&0000&0&0&1",
        {{ "HID\\\\VID_{vid}&PID_{pid}&REV_0000&{tag}_0{n}", "HID\\\\VID_{vid}&PID_{pid}&{tag}_0{n}",
          "HID\\\\VID_{vid}&UP:0001_U:0005", "HID_DEVICE_SYSTEM_GAME", "HID_DEVICE_UP:0001_U:0005",
          "HID_DEVICE" }},
        "{{4d616465-6972-6148-4944-58494e00000{n + 1}}}",
        "Microsoft", "Controller (XBOX 360 For Windows)", "0000", {n},
    }},
""" for n in range(4) for kind, more, tag in (("HIDPAD_KIND_XBOX", "", "IG"), ("HIDPAD_KIND_XINPUT", "-xinput", "XI")))
    swap("build/hidpad/hidpad_ids.h", [
        ("#define HIDPAD_KIND_GENERIC   2\n", """#define HIDPAD_KIND_GENERIC   2
#define HIDPAD_KIND_XBOX      3
#define HIDPAD_KIND_XINPUT    4    /* the entry after its HIDPAD_KIND_XBOX */
#define HIDPAD_XBOX_DEVICES   8    /* two for each player, one after the other */
/* GUID_DEVINTERFACE_WINEXINPUT */
#define HIDPAD_XINPUT_INTERFACE_GUID "{6c53d5fd-6480-440f-b618-476750c5e1a6}"
#define HIDPAD_CLASS(id) ((id)->kind == HIDPAD_KIND_XINPUT ? HIDPAD_XINPUT_INTERFACE_GUID : HIDPAD_HID_INTERFACE_GUID)
"""),
        ("""        "Madeira", "Madeira Gamepad", "",\n    },\n""", """        "Madeira", "Madeira Gamepad", "",\n    },\n""" + who("steam", "28DE", "11FF") + who("x360", "045E", "028E")),
        ("    const char *serial;\n};", "    const char *serial;\n    unsigned int pad;           /* which of the four Xbox controllers */\n};"),
        ('id->instance, "\\\\", HIDPAD_HID_INTERFACE_GUID };', 'id->instance, "\\\\", HIDPAD_CLASS( id ) };'),
    ])
    swap("build/hidpad/hidpad_reports.h", [
        ("static inline const unsigned char *hidpad_descriptor(", '#include "/ours/xbox_pad.h"\n\nstatic inline const unsigned char *hidpad_descriptor('),
        ("    *size = sizeof(hidpad_generic_descriptor);\n", """    if (id->kind == HIDPAD_KIND_XBOX)
    {
        *size = sizeof(hidpad_xbox_descriptor);
        return hidpad_xbox_descriptor;
    }
    if (id->kind == HIDPAD_KIND_XINPUT)
    {
        *size = sizeof(hidpad_xinput_descriptor);
        return hidpad_xinput_descriptor;
    }
    *size = sizeof(hidpad_generic_descriptor);
"""),
        ("    return hidpad_generic_input( pad, buf );\n", """    if (id->kind == HIDPAD_KIND_XBOX) return hidpad_xbox_input( pad, buf );
    if (id->kind == HIDPAD_KIND_XINPUT) return hidpad_xinput_input( pad, buf );
    return hidpad_generic_input( pad, buf );
"""),
    ])
    # The registry's entries, for each device that there is
    swap("build/ntdll-unix/server_ios.c", [
        ("static const struct hidpad_identity *ios_hidpad_live_identity( char *link, unsigned int size )\n{\n    unsigned int i;\n\n    for (i = 0; i < ARRAY_SIZE(hidpad_identities); i++)",
         "static const struct hidpad_identity *ios_hidpad_live_identity( unsigned int i, char *link, unsigned int size )\n{\n    for (; i < ARRAY_SIZE(hidpad_identities); i++)"),
        ("static void ios_hidpad_publish(void)\n", "static void ios_hidpad_publish_from( unsigned int from )\n"),
        ("    if (!(id = ios_hidpad_live_identity( link, sizeof(link) )))\n    {\n", "    if (!(id = ios_hidpad_live_identity( from, link, sizeof(link) )))\n    {\n        if (from) return;\n"),
        ('"%s\\\\##?#%s", HIDPAD_HID_INTERFACE_GUID, link', '"%s\\\\##?#%s", HIDPAD_CLASS( id ), link'),
        ('"%s\\\\##?#%s\\\\#", HIDPAD_HID_INTERFACE_GUID, link', '"%s\\\\##?#%s\\\\#", HIDPAD_CLASS( id ), link'),
        ('"%s\\\\##?#%s\\\\#\\\\Control", HIDPAD_HID_INTERFACE_GUID, link', '"%s\\\\##?#%s\\\\#\\\\Control", HIDPAD_CLASS( id ), link'),
        ("                    id->env, id->vid, id->pid, written, symlink );\n}\n",
         "                    id->env, id->vid, id->pid, written, symlink );\n    ios_hidpad_publish_from( id - hidpad_identities + 1 );\n}\n\nstatic void ios_hidpad_publish(void)\n{\n    ios_hidpad_publish_from( 0 );\n}\n"),
    ])
    # The devices. Their states are those of the controllers in Madeira's XInput, which the app sets (GameWindow.m). They report changes only, as real ones do,
    # and while Steam has no controller for the game they are not there: XInput looks for them every two seconds.
    swap("build/wineserver/hidpad_ios.c", [
        ("    unsigned int                  opens, reads, outputs, features, refused;\n", """    unsigned int                  opens, reads, outputs, features, refused;
    unsigned int                  input_id, raw_packet, raws;
    unsigned char                 haptics[HIDPAD_XINPUT_FEATURE_LEN];
    struct timeout_user          *rumble_end;
"""),
        ("static struct object *hidpad_device_open_file( struct object *obj, unsigned int access,\n                                               unsigned int sharing, unsigned int options )\n{\n    struct hidpad_device *device = (struct hidpad_device *)obj;\n    struct hidpad_file *file;\n",
         """static int hidpad_now( const struct hidpad_device *device, struct winios_hidpad *pad )
{
    struct winios_gamepad x;

    if (device->id->kind < HIDPAD_KIND_XBOX)
    {
        winios_hidpad_get_state( pad );
        return 1;
    }
    memset( pad, 0, sizeof(*pad) );
    pad->battery = WINIOS_HIDPAD_BATTERY_UNKNOWN;
    if (!winios_gamepad_get_state( device->id->pad, &x )) return 0;
    pad->connected = 1;
    pad->packet = x.packet;
    pad->buttons = x.buttons;
    pad->lx = x.lx; pad->ly = x.ly; pad->rx = x.rx; pad->ry = x.ry;
    pad->left_trigger = x.left_trigger; pad->right_trigger = x.right_trigger;
    return 1;
}

static struct object *hidpad_device_open_file( struct object *obj, unsigned int access,
                                               unsigned int sharing, unsigned int options )
{
    struct hidpad_device *device = (struct hidpad_device *)obj;
    struct hidpad_file *file;
    struct winios_hidpad pad;

    if (!hidpad_now( device, &pad ))
    {
        set_error( STATUS_DEVICE_NOT_CONNECTED );
        return NULL;
    }
"""),
        ("static void hidpad_file_destroy( struct object *obj )\n{\n", """/* XInput's two motors. As in winebus.sys they stop after a time that the device's feature report says. */
static void hidpad_rumble_over( void *private )
{
    struct hidpad_device *device = private;

    device->rumble_end = NULL;
    winios_gamepad_set_vibration( device->id->pad, 0, 0 );
}

static void hidpad_rumble( struct hidpad_device *device, unsigned int low, unsigned int high )
{
    unsigned int i, ms = ~0u, limit;

    if (device->rumble_end) remove_timeout_user( device->rumble_end );
    device->rumble_end = NULL;
    winios_gamepad_set_vibration( device->id->pad, low, high );
    if (!device->outputs) fprintf( stderr, "[hid-pad] first rumble: %u %u\\n", low, high );
    if (!low && !high) return;
    for (i = 0; i < 4; i++)
    {
        memcpy( &limit, device->haptics + 1 + i * 8 + 4, sizeof(limit) );
        if (limit < ms) ms = limit;
    }
    device->rumble_end = add_timeout_user( -(timeout_t)ms * (TICKS_PER_SEC / 1000), hidpad_rumble_over, device );
}

static void hidpad_file_destroy( struct object *obj )
{
"""),
        ("    list_remove( &file->entry );\n", "    list_remove( &file->entry );\n    if (list_empty( &device->files ) && device->rumble_end) hidpad_rumble( device, 0, 0 );\n"),
        ("static int hidpad_report_due( const struct hidpad_file *file, const struct winios_hidpad *pad )\n{\n    timeout_t since = monotonic_time - file->last_report;\n",
         """static int hidpad_report_due( const struct hidpad_file *file, const struct winios_hidpad *pad )
{
    timeout_t since = monotonic_time - file->last_report;

    if (file->device->id->kind >= HIDPAD_KIND_XBOX) return !file->last_report || pad->packet != file->last_packet;
"""),
        ("    if (!(async = find_pending_async( &file->read_q ))) return;\n    winios_hidpad_get_state( &pad );\n    if (hidpad_report_due",
         """    if (!(async = find_pending_async( &file->read_q ))) return;
    if (!hidpad_now( device, &pad ))
        async_request_complete( async, STATUS_DEVICE_NOT_CONNECTED, 0, 0, NULL );
    else if (hidpad_report_due"""),
        ("            return;\n        }\n        winios_hidpad_get_state( &pad );\n", "            return;\n        }\n        hidpad_now( device, &pad );\n"),
        ("static void hidpad_start_clock( struct hidpad_device *device )\n{\n    if (!device->clock) device->clock = add_timeout_user( -HIDPAD_TICK, hidpad_clock, device );\n}\n",
         """static void hidpad_start_clock( struct hidpad_device *device )
{
    struct winios_hidpad pad;

    if (device->clock) return;
    /* the server's loop looks around every millisecond anyway (fd_ios.c) */
    device->clock = add_timeout_user( device->id->kind < HIDPAD_KIND_XBOX ? -HIDPAD_TICK : hidpad_now( device, &pad ) ? -HIDPAD_MIN_GAP : -TICKS_PER_SEC / 4,
                                      hidpad_clock, device );
}

/* Raw input (WM_INPUT), which hidclass.sys sends beside the reports that are read. queue_ios.c knows who wants it. */
extern int rawhid_wanted( unsigned int usage );
extern void send_rawhid( unsigned int device, unsigned int usage, const void *report, data_size_t size );
#define HIDPAD_USAGE 0x00010005    /* a gamepad of the generic desktop page */
static struct hidpad_device *raw_devices[HIDPAD_XBOX_DEVICES / 2];

void hidpad_raw_changed(void)
{
    unsigned int i;

    if (!raw_devices[0] || !rawhid_wanted( HIDPAD_USAGE )) return;
    for (i = 0; i < ARRAY_SIZE(raw_devices); i++) if (raw_devices[i]) hidpad_start_clock( raw_devices[i] );
}

static int hidpad_send_raw( struct hidpad_device *device )
{
    unsigned char report[HIDPAD_DUALSENSE_INPUT_LEN];
    struct winios_hidpad pad;

    if (device->id->kind != HIDPAD_KIND_XBOX || !rawhid_wanted( HIDPAD_USAGE )) return 0;
    if (!hidpad_now( device, &pad ) || pad.packet == device->raw_packet) return 1;
    device->raw_packet = pad.packet;
    if (!device->raws++) fprintf( stderr, "[hid-pad] raw input %u: first report\\n", device->id->pad );
    send_rawhid( HIDPAD_RAWINPUT_HANDLE + device->id->pad * 2, HIDPAD_USAGE, report,
                 hidpad_input_report( device->id, &pad, &device->state, monotonic_time / 10, report ));
    return 1;
}
"""),
        ("    if (pending) hidpad_start_clock( device );\n", "    pending |= hidpad_send_raw( device );\n    if (pending) hidpad_start_clock( device );\n"),
        ("    if (get_reply_max_size() < device->input_len[1])\n", "    if (get_reply_max_size() < device->input_len[device->input_id])\n"),
        ("    else if (!device->outputs)\n        fprintf( stderr, \"[hid-pad] ml2101 first output report",
         "    else if (device->id->kind == HIDPAD_KIND_XINPUT)\n        hidpad_rumble( device, data[1] | data[2] << 8, data[3] | data[4] << 8 );\n    else if (!device->outputs)\n        fprintf( stderr, \"[hid-pad] ml2101 first output report"),
        ("    case IOCTL_HID_GET_FEATURE:\n", """    case IOCTL_HID_GET_FEATURE:
        if (device->id->kind == HIDPAD_KIND_XINPUT && in_size && in[0] == device->haptics[0] && get_reply_max_size() >= sizeof(device->haptics))
        {
            set_reply_data( device->haptics, sizeof(device->haptics) );
            return;
        }
"""),
        ("        else if (device->features++ < 2 * HIDPAD_LOG_LIMIT)\n            fprintf( stderr, \"[hid-pad] ml2101 feature report %#x written",
         "        else if (device->id->kind == HIDPAD_KIND_XINPUT)\n            for (len = 0; len < 4; len++) memcpy( device->haptics + 1 + len * 8 + 4, in + 1 + len * 8 + 4, 4 );\n        else if (device->features++ < 2 * HIDPAD_LOG_LIMIT)\n            fprintf( stderr, \"[hid-pad] ml2101 feature report %#x written"),
        ("        hidpad_reply_ulong( HIDPAD_RAWINPUT_HANDLE );\n", "        hidpad_reply_ulong( HIDPAD_RAWINPUT_HANDLE + device->id->pad * 2 + (device->id->kind == HIDPAD_KIND_XINPUT) );\n"),
        ("void madeira_hidpad_init( void )\n{\n    const struct hidpad_identity *id = hidpad_identity_from_env( getenv( \"MADEIRA_HIDPAD\" ) );\n",
         """static void hidpad_create( const struct hidpad_identity *id );

void madeira_hidpad_init( void )
{
    const struct hidpad_identity *id = hidpad_identity_from_env( getenv( "MADEIRA_HIDPAD" ) );

    unsigned int i;

    memset( raw_devices, 0, sizeof(raw_devices) );
    if (!id) return;
    for (i = 0; i < (id->kind == HIDPAD_KIND_XBOX ? HIDPAD_XBOX_DEVICES : 1); i++) hidpad_create( id + i );
}

static void hidpad_create( const struct hidpad_identity *id )
{
    /* struct hid_haptics_features in winebus.sys: rumble, buzz, and the triggers' two, each with its waveform, duration and longest time in ms */
    static const unsigned char haptics[HIDPAD_XINPUT_FEATURE_LEN] =
        { 1, 0x05, 0x10, 0, 0, 0xe8, 0x03, 0, 0, 0x04, 0x10, 0, 0, 0xe8, 0x03, 0, 0, 0x05, 0x10, 0, 0, 0xe8, 0x03, 0, 0, 0x05, 0x10, 0, 0, 0xe8, 0x03, 0, 0 };
    char nt_name[] = HIDPAD_NT_DEVICE;
"""),
        ("    void *preparsed;\n\n    if (!id) return;\n", "    void *preparsed;\n\n"),
        ("HIDPAD_DUALSENSE_INPUT_LEN : HIDPAD_GENERIC_INPUT_LEN;\n",
         "HIDPAD_DUALSENSE_INPUT_LEN :\n             id->kind == HIDPAD_KIND_XBOX ? HIDPAD_XBOX_INPUT_LEN :\n             id->kind == HIDPAD_KIND_XINPUT ? HIDPAD_XINPUT_INPUT_LEN : HIDPAD_GENERIC_INPUT_LEN;\n"),
        ("        input[1] != expect)\n", "        input[id->kind != HIDPAD_KIND_XBOX] != expect)\n"),
        ("cannot create %s: %#x\\n\", HIDPAD_NT_DEVICE, get_error() );", "cannot create %s: %#x\\n\", nt_name, get_error() );"),
        ("    hidpad_ascii_name( HIDPAD_NT_DEVICE, nameW,", "    nt_name[sizeof(nt_name) - 2] += id->pad * 2 + (id->kind == HIDPAD_KIND_XINPUT);\n    hidpad_ascii_name( nt_name, nameW,"),
        ("    device->id = id;\n", """    device->id = id;
    device->input_id = id->kind != HIDPAD_KIND_XBOX;
    device->raw_packet = device->raws = 0;
    memcpy( device->haptics, haptics, sizeof(haptics) );
    device->rumble_end = NULL;
    if (id->kind == HIDPAD_KIND_XBOX) raw_devices[id->pad] = device;
"""),
        ("             input[1], output[id->kind == HIDPAD_KIND_DUALSENSE ? 2 : 0], feature[0x20], size, link );",
         "             input[device->input_id], output[id->kind == HIDPAD_KIND_DUALSENSE ? 2 : id->kind == HIDPAD_KIND_XINPUT], feature[id->kind == HIDPAD_KIND_XINPUT ? 1 : 0x20], size, link );"),
    ])
    swap("build/wineserver/queue_ios.c", [
        ("    else list_add_tail( &rawinput_processes, &process->rawinput_entry );\n", """    else
    {
        extern void hidpad_raw_changed(void);
        list_add_tail( &rawinput_processes, &process->rawinput_entry );
        hidpad_raw_changed();
    }
"""),
        ("/* queue a hardware message for a mouse event */\n", """/* for the controller (hidpad_ios.c) */
int rawhid_wanted( unsigned int usage )
{
    struct process *process;

    LIST_FOR_EACH_ENTRY( process, &rawinput_processes, struct process, rawinput_entry )
        if (find_rawinput_device( process, usage )) return 1;
    return 0;
}

void send_rawhid( unsigned int device, unsigned int usage, const void *report, data_size_t size )
{
    struct hw_msg_source source = { IMDT_UNAVAILABLE, IMO_HARDWARE };
    struct rawinput_message raw_msg = {0};
    struct winstation *winstation;
    struct desktop *desktop;

    if (!(winstation = get_visible_winstation()) || !(desktop = get_input_desktop( winstation ))) return;
    if ((raw_msg.foreground = get_foreground_thread( desktop, 0 )))
    {
        raw_msg.source             = source;
        raw_msg.time               = get_tick_count();
        raw_msg.message            = WM_INPUT;
        raw_msg.hid_report         = report;
        raw_msg.rawinput.type      = RIM_TYPEHID;
        raw_msg.rawinput.device    = device;
        raw_msg.rawinput.wparam    = RIM_INPUT;
        raw_msg.rawinput.usage     = usage;
        raw_msg.data.hid.dwCount   = 1;
        raw_msg.data.hid.dwSizeHid = size;
        dispatch_rawinput_message( desktop, &raw_msg );
        release_object( raw_msg.foreground );
    }
    release_object( desktop );
}

/* queue a hardware message for a mouse event */
"""),
    ])
