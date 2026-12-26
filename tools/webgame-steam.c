#include <windows.h>
#include <stdint.h>
#include <stdio.h>

// SteamClient010 has a master server updater before its matchmaking servers.
#define METHOD __attribute__((thiscall))
typedef struct { void **methods; } Object;
static void *clientMethods[37], *userMethods[29], *appsMethods[34];
static Object client={clientMethods}, user={userMethods}, apps={appsMethods};
static void *apps5Methods[20];
static Object apps5={apps5Methods};
static void *oldMethods[24];
static Object oldClient={oldMethods};
static int pipeId, userId;
static void *utilsMethods[34];
static Object utils={utilsMethods};
static void *ticketMethods[1];
static Object ticket={ticketMethods};
static void *statsMethods[64], *otherMethods[128];
static Object stats={statsMethods}, other={otherMethods};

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
static BOOL METHOD shutdownClient(Object *self) { return !!number("shutdown"); }
static BOOL METHOD requestStats(Object *self) { return !!number("requestStats"); }
static int METHOD connectUser(Object *self,int p) { return p==pipeId ? (userId=(int)number("connect")) : 0; }
static void METHOD disconnect(Object *self,int p,int u) { if(p==pipeId && u==userId) number("disconnect"); }
static Object *missing(const char *version) {
    char call[72];
    snprintf(call,sizeof(call),"unsupported_%.56s",version);
    number(call);
    return NULL;
}
static Object *METHOD getUser(Object *self,int u,int p,const char *version) {
    if (strcmp(version,"SteamUser019") && strcmp(version,"SteamUser017") && strcmp(version,"SteamUser016") &&
        strcmp(version,"SteamUser014")) return missing(version);
    return p==pipeId && u==userId && number("user") ? &user : NULL;
}
static Object *METHOD getApps(Object *self,int u,int p,const char *version) {
    if (!strcmp(version,"STEAMAPPS_INTERFACE_VERSION005"))
        return p==pipeId && u==userId && number("apps") ? &apps5 : NULL;
    if (strcmp(version,"STEAMAPPS_INTERFACE_VERSION008") && strcmp(version,"STEAMAPPS_INTERFACE_VERSION006") &&
        strcmp(version,"STEAMAPPS_INTERFACE_VERSION004") && strcmp(version,"STEAMAPPS_INTERFACE_VERSION003")) return missing(version);
    return p==pipeId && u==userId && number("apps") ? &apps : NULL;
}
static int METHOD handle(Object *self) { return (int)number("handle"); }
static Object *METHOD getUtils(Object *self,int p,const char *version) {
    if (strcmp(version,"SteamUtils009") && strcmp(version,"SteamUtils006") && strcmp(version,"SteamUtils005") &&
        strcmp(version,"SteamUtils004")) return missing(version);
    return p==pipeId && number("utils") ? &utils : NULL;
}
static Object *METHOD generic(Object *self,int u,int p,const char *version) {
    if (!strcmp(version,"STEAMAPPTICKET_INTERFACE_VERSION001"))
        return p==pipeId && u==userId && number("ticket") ? &ticket : NULL;
    if (!strncmp(version,"SteamUser0",10)) return getUser(self,u,p,version);
    if (!strncmp(version,"SteamUtils",10)) return getUtils(self,p,version);
    if (!strncmp(version,"STEAMAPPS_",10)) return getApps(self,u,p,version);
    if (p!=pipeId || u!=userId || strlen(version)>60) return NULL;
    char call[72];
    snprintf(call,sizeof(call),"iface_%s",version);
    if (!number(call)) return NULL;
    return !strncmp(version,"STEAMUSERSTATS_INTERFACE_VERSION",32) ? &stats : &other;
}
static unsigned METHOD ownership(Object *self,unsigned app,void *data,unsigned capacity,unsigned *appAt,
                                 unsigned *userAt,unsigned *sigAt,unsigned *sigSize) {
    if (!data || !capacity || app!=number("appid")) return 0;
    char request[128]="ownership";
    struct { unsigned size,app,user,sig,len; unsigned char bytes[4096]; } reply={0};
    HANDLE file=CreateFileA("C:\\ddsteam.bin",GENERIC_READ|GENERIC_WRITE,0,NULL,CREATE_ALWAYS,FILE_ATTRIBUTE_TEMPORARY|FILE_FLAG_DELETE_ON_CLOSE,NULL);
    if (file==INVALID_HANDLE_VALUE) return 0;
    DWORD n=0;
    int ok=WriteFile(file,request,sizeof(request),&n,NULL) && n==sizeof(request) &&
        SetFilePointer(file,0,NULL,FILE_BEGIN)==0 && ReadFile(file,&reply,sizeof(reply),&n,NULL) && n==sizeof(reply);
    CloseHandle(file);
    if (!ok || !reply.size || reply.size>capacity || reply.size>sizeof(reply.bytes)) return 0;
    memcpy(data,reply.bytes,reply.size);
    if (appAt) *appAt=reply.app;
    if (userAt) *userAt=reply.user;
    if (sigAt) *sigAt=reply.sig;
    if (sigSize) *sigSize=reply.len;
    return reply.size;
}
static unsigned METHOD appId(Object *self) { return number("appid"); }
static unsigned METHOD universe(Object *self) { return number("universe"); }
static BOOL METHOD logged(Object *self) { return !!number("logged"); }
static uint64_t *METHOD steamId(Object *self,uint64_t *id) { *id=number("steamid"); return id; }
static BOOL METHOD subscribed(Object *self) { return !!number("subscribed"); }
static unsigned METHOD installDir(Object *self,unsigned app,char *path,unsigned size) {
    const char folder[]="C:\\files";
    if(app!=number("appid") || !path || size<sizeof(folder) || !number("installed")) return 0;
    memcpy(path,folder,sizeof(folder));
    return sizeof(folder)-1;
}
static BOOL METHOD owns(Object *self,unsigned app) { return app==number("appid") && number("owns"); }
static unsigned METHOD depots(Object *self,unsigned app,unsigned *out,unsigned size) {
    char buf[128]={0};
    if (app!=number("appid") || !out || !exchange("depots",buf)) return 0;
    unsigned n=0;
    char *p=buf;
    while (*p && n<size) {
        out[n++]=strtoul(p,&p,10);
        if (*p!=',') break;
        p++;
    }
    return n;
}
static unsigned METHOD legacyDepots(Object *self,unsigned *out,unsigned size) {
    return depots(self,number("appid"),out,size);
}
static BOOL METHOD installed(Object *self,unsigned app) { return app==number("appid") && number("installed"); }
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
#define SLOT(n) static void METHOD slot##n(Object *self) { missing(#n); unsupported(self); }
#define ALL(X) X(0) X(1) X(2) X(3) X(4) X(5) X(6) X(7) X(8) X(9) X(10) X(11) X(12) X(13) X(14) X(15) X(16) X(17) X(18) X(19) X(20) X(21) X(22) X(23) X(24) X(25) X(26) X(27) X(28) X(29) X(30) X(31) X(32) X(33) X(34) X(35) X(36)
ALL(SLOT)
#define ENTRY(n) slot##n,
static void *fallback[]={ALL(ENTRY)};
__declspec(dllexport) void * __cdecl CreateInterface(const char *name,int *error) {
    memcpy(clientMethods,fallback,sizeof(clientMethods));
    memcpy(userMethods,fallback,sizeof(userMethods));
    memcpy(utilsMethods,fallback,sizeof(utilsMethods));
    memcpy(appsMethods,fallback,sizeof(appsMethods));
    for (unsigned i=0; i<128; i++) otherMethods[i]=i<37 ? fallback[i] : (void *)unsupported;
    memcpy(statsMethods,otherMethods,sizeof(statsMethods));
    statsMethods[0]=requestStats;
    clientMethods[9]=getUtils;
    utilsMethods[9]=appId;
    utilsMethods[2]=universe;
    int old=!strcmp(name,"SteamClient010");
    if((strcmp(name,"SteamClient017") && strcmp(name,"SteamClient012") && !old) || !number("client")) {
        if (!strncmp(name,"Steam",5)) missing(name);
        if(error) *error=1;
        return NULL;
    }
    clientMethods[0]=create;
    clientMethods[1]=release;
    clientMethods[2]=connectUser;
    clientMethods[4]=disconnect;
    clientMethods[5]=getUser;
    clientMethods[8]=generic;
    clientMethods[10]=generic;
    clientMethods[11]=generic;
    clientMethods[12]=generic;
    clientMethods[13]=generic;
    clientMethods[17]=generic;
    clientMethods[16]=generic;
    clientMethods[22]=shutdownClient;
    clientMethods[23]=generic;
    ticketMethods[0]=ownership;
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
    memcpy(apps5Methods,appsMethods,sizeof(apps5Methods));
    apps5Methods[17]=legacyDepots;
    if(error) *error=0;
    if (old) {
        memcpy(oldMethods,clientMethods,sizeof(oldMethods));
        oldMethods[11]=unsupported;
        oldMethods[12]=generic;
        oldMethods[13]=generic;
        oldMethods[14]=generic;
        oldMethods[15]=unsupported;
        oldMethods[16]=getApps;
        oldMethods[17]=generic;
        oldMethods[18]=generic;
        return &oldClient;
    }
    return &client;
}
