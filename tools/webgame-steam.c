#include <windows.h>
#include <stdint.h>
#include <stdio.h>

// Win32 SteamClient017 calls used by Valve's legacy Steam.dll. Each request is handled by the running Steam client.
#define METHOD __attribute__((thiscall))
typedef struct { void **methods; } Object;
static void *clientMethods[37], *userMethods[29], *appsMethods[34];
static Object client={clientMethods}, user={userMethods}, apps={appsMethods};
static int pipeId, userId;
static void *utilsMethods[34];
static Object utils={utilsMethods};

static int exchange(const char *name, char *result) {
    char request[128]={0};
    lstrcpynA(request,name,sizeof(request));
    HANDLE file=CreateFileA("C:\\ddsteam.bin",GENERIC_READ|GENERIC_WRITE,0,NULL,CREATE_ALWAYS,FILE_ATTRIBUTE_TEMPORARY|FILE_FLAG_DELETE_ON_CLOSE,NULL);
    if (file==INVALID_HANDLE_VALUE) return 0;
    DWORD n=0;
    int ok=WriteFile(file,request,sizeof(request),&n,NULL) && n==sizeof(request) &&
        SetFilePointer(file,0,NULL,FILE_BEGIN)==0 && ReadFile(file,result,128,&n,NULL) && n==128;
    CloseHandle(file);
    result[127]=0;
    return ok && result[0] && strcmp(request,result);
}
static uint64_t number(const char *name) {
    char buf[128]={0};
    if (!exchange(name,buf)) return 0;
    uint64_t n=0;
    for(char *p=buf; *p; ++p) {
        if (*p<'0'||*p>'9') return 0;
        n=n*10+(*p-'0');
    }
    return n;
}
static int METHOD create(Object *self) { return pipeId=(int)number("pipe"); }
static BOOL METHOD release(Object *self,int p) { return p==pipeId && number("release"); }
static int METHOD connectUser(Object *self,int p) { return p==pipeId ? (userId=(int)number("connect")) : 0; }
static void METHOD disconnect(Object *self,int p,int u) { if(p==pipeId && u==userId) number("disconnect"); }
static Object *METHOD getUser(Object *self,int u,int p,const char *version) {
    return p==pipeId && u==userId && !strcmp(version,"SteamUser019") && number("user") ? &user : NULL;
}
static Object *METHOD getApps(Object *self,int u,int p,const char *version) {
    return p==pipeId && u==userId && !strcmp(version,"STEAMAPPS_INTERFACE_VERSION008") && number("apps") ? &apps : NULL;
}
static int METHOD handle(Object *self) { return (int)number("handle"); }
static Object *METHOD getUtils(Object *self,int p,const char *version) {
    return p==pipeId && !strcmp(version,"SteamUtils009") && number("utils") ? &utils : NULL;
}
static unsigned METHOD appId(Object *self) { return number("appid"); }
static unsigned METHOD universe(Object *self) { return number("universe"); }
static BOOL METHOD logged(Object *self) { return !!number("logged"); }
static uint64_t *METHOD steamId(Object *self,uint64_t *id) { *id=number("steamid"); return id; }
static BOOL METHOD subscribed(Object *self) { return !!number("subscribed"); }
static unsigned METHOD installDir(Object *self,unsigned app,char *path,unsigned size) {
    const char folder[]="C:\\files";
    if(app!=3480 || !path || size<sizeof(folder) || GetFileAttributesA("C:\\files\\Peggle.exe")==INVALID_FILE_ATTRIBUTES) return 0;
    memcpy(path,folder,sizeof(folder));
    return sizeof(folder)-1;
}
static BOOL METHOD owns(Object *self,unsigned app) { return app==3480 && number("owns3480"); }
static unsigned METHOD depots(Object *self,unsigned app,unsigned *out,unsigned size) {
    char buf[128]={0};
    if (app!=3480 || !out || !exchange("depots",buf)) return 0;
    unsigned n=0;
    char *p=buf;
    while (*p && n<size) {
        out[n++]=strtoul(p,&p,10);
        if (*p!=',') break;
        p++;
    }
    return n;
}
static BOOL METHOD installed(Object *self,unsigned app) { return app==3480 && number("installed"); }
static BOOL METHOD low(Object *self) { return !!number("low"); }
static BOOL METHOD cafe(Object *self) { return !!number("cafe"); }
static int METHOD buildId(Object *self) { return number("build"); }
static uint64_t *METHOD owner(Object *self,uint64_t *id) { *id=number("owner"); return id; }
static const char *METHOD language(Object *self) {
    static char lang[128];
    return exchange("language",lang) ? lang : NULL;
}
static void METHOD unsupported(Object *self) {
    MessageBoxA(NULL,"This version of the game requested an unsupported Steam interface.","DroidDeck",MB_ICONERROR);
    ExitProcess(99);
}
__declspec(dllexport) void * __cdecl CreateInterface(const char *name,int *error) {
    for (unsigned i=0; i<37; ++i) clientMethods[i]=unsupported;
    for (unsigned i=0; i<29; ++i) userMethods[i]=unsupported;
    for (unsigned i=0; i<34; ++i) appsMethods[i]=utilsMethods[i]=unsupported;
    clientMethods[9]=getUtils;
    utilsMethods[9]=appId;
    utilsMethods[2]=universe;
    if(strcmp(name,"SteamClient017") || !number("client")) {
        if(error) *error=1;
        return NULL;
    }
    clientMethods[0]=create;
    clientMethods[1]=release;
    clientMethods[2]=connectUser;
    clientMethods[4]=disconnect;
    clientMethods[5]=getUser;
    clientMethods[15]=getApps;
    userMethods[0]=handle;
    userMethods[1]=logged;
    userMethods[2]=steamId;
    appsMethods[0]=subscribed;
    appsMethods[18]=installDir;
    appsMethods[17]=depots;
    appsMethods[19]=installed;
    appsMethods[20]=owner;
    appsMethods[23]=buildId;
    appsMethods[1]=low;
    appsMethods[2]=cafe;
    appsMethods[4]=language;
    appsMethods[6]=owns;
    if(error) *error=0;
    return &client;
}
