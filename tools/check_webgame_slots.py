"""Compare Win32 bridge slots with a local Proton lsteamclient checkout."""
import re
import sys
from pathlib import Path

root = Path(sys.argv[1]) / "lsteamclient"
bridge = Path(__file__).with_name("webgame-steam.c").read_text()
interfaces = {
    "client": ("ISteamClient", "SteamClient012", "SteamClient017"),
    "old": ("ISteamClient", "SteamClient010"),
    "user": ("ISteamUser", "SteamUser014", "SteamUser016", "SteamUser017", "SteamUser019"),
    "apps": ("ISteamApps", "STEAMAPPS_INTERFACE_VERSION003", "STEAMAPPS_INTERFACE_VERSION004", "STEAMAPPS_INTERFACE_VERSION006", "STEAMAPPS_INTERFACE_VERSION008"),
    "apps5": ("ISteamApps", "STEAMAPPS_INTERFACE_VERSION005"),
    "stats": ("ISteamUserStats", "STEAMUSERSTATS_INTERFACE_VERSION009", "STEAMUSERSTATS_INTERFACE_VERSION010", "STEAMUSERSTATS_INTERFACE_VERSION011"),
    "utils": ("ISteamUtils", "SteamUtils004", "SteamUtils005", "SteamUtils006", "SteamUtils009"),
    "ticket": ("ISteamAppTicket", "STEAMAPPTICKET_INTERFACE_VERSION001"),
}
names = dict(requestStats="RequestCurrentStats", shutdownClient="BShutdownIfAllPipesClosed",
             ownership="GetAppOwnershipTicketData", create="CreateSteamPipe", release="BReleaseSteamPipe", connectUser="ConnectToGlobalUser",
             disconnect="ReleaseUser", getUser="GetISteamUser", getUtils="GetISteamUtils", getApps="GetISteamApps",
             appId="GetAppID", universe="GetConnectedUniverse", handle="GetHSteamUser", logged="BLoggedOn",
             steamId="GetSteamID", subscribed="BIsSubscribed", installDir="GetAppInstallDir", depots="GetInstalledDepots",
             installed="BIsAppInstalled", owner="GetAppOwner", buildId="GetAppBuildId", low="BIsLowViolence",
             cafe="BIsCybercafe", language="GetCurrentGameLanguage", owns="BIsSubscribedApp")
names["legacyDepots"] = "GetInstalledDepots"
count = 0
for table, (interface, *versions) in interfaces.items():
    entries = re.findall(rf"{table}Methods\[(\d+)\]\s*=\s*(\w+);", bridge)
    if not entries:
        raise ValueError(f"No assignments found for {table}")
    if table == "apps5":
        shared = {i: fn for i, fn in re.findall(r"appsMethods\[(\d+)\]\s*=\s*(\w+);", bridge) if int(i)<20}
        entries = (shared | dict(entries)).items()
    if table == "old":
        shared = dict(re.findall(r"clientMethods\[(\d+)\]\s*=\s*(\w+);", bridge))
        entries = (shared | dict(entries)).items()
    for version in versions:
        key = f"{interface}_{version}"
        source = (root / f"cpp{key}.cpp").read_text()
        if table == "apps5" and "iface->GetInstalledDepots( params->pvecDepots, params->cMaxDepots )" not in source:
            raise ValueError("Check the Steam Apps 005 depot signature")
        methods = re.findall(rf"^NTSTATUS {key}_(\w+)\(", source, re.M)
        for index, target in entries:
            if target == "unsupported":
                continue
            if version.endswith("003") and table == "apps" and int(index) >= 8:
                continue
            if version.endswith("004") and table == "apps" and int(index) >= 17:
                continue
            if version.endswith("006") and table == "apps" and target == "buildId":
                continue
            actual = methods[int(index)]
            if target == "generic":
                if actual not in ("GetISteamGenericInterface", "GetISteamFriends", "GetISteamUserStats", "GetISteamRemoteStorage",
                                  "GetISteamMatchmaking", "GetISteamMatchmakingServers", "GetISteamNetworking", "GetISteamHTTP"):
                    raise ValueError(f"{version}[{index}] cannot use generic for {actual}")
            elif names[target] != actual:
                raise ValueError(f"{version}[{index}] expected {names[target]}, got {actual}")
            count += 1
print(f"{count} Steam interface slots match Proton")
