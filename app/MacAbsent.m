// macOS features iOS lacks whose functions report a status: they answer with macOS's own "not available" codes.
// Without this the generated stand-ins return 0, which means success, and the caller then uses a result that was never filled in.
#include <stdbool.h>
#include <stdint.h>
#include <math.h>
#include "SdlWindows.h"

#define EX __attribute__((visibility("default")))
#define SAYS(code, name) EX int32_t name(void) { return code; }
#define KEYCHAIN(name) SAYS(-25291, name)   // errSecNotAvailable
#define DENIED(name) SAYS(-60005, name)     // errAuthorizationDenied
#define PRINTER(name) SAYS(-30867, name)    // kPMNoDefaultPrinter
#define DISPLAYLINK(name) SAYS(-6660, name) // kCVReturnError
#define FEEDBACK(name) SAYS((int32_t)0xE00002C7, name) // kIOReturnUnsupported

SAYS(-25263, SecTrustSettingsCopyCertificates) SAYS(-25263, SecTrustSettingsCopyTrustSettings)  // errSecNoTrustSettings
SAYS(-25300, SecKeychainFindGenericPassword) SAYS(-25300, SecIdentitySearchCopyNext)            // errSecItemNotFound
KEYCHAIN(SecACLCopyContents) KEYCHAIN(SecACLSetContents) KEYCHAIN(SecAccessCopyACLList) KEYCHAIN(SecAccessCreate)
KEYCHAIN(SecCodeCopyGuestWithAttributes) KEYCHAIN(SecIdentitySearchCreate) KEYCHAIN(SecKeychainAddCallback)
KEYCHAIN(SecKeychainAddGenericPassword) KEYCHAIN(SecKeychainCopyDefault) KEYCHAIN(SecKeychainGetStatus)
KEYCHAIN(SecKeychainGetUserInteractionAllowed) KEYCHAIN(SecKeychainItemCopyKeychain) KEYCHAIN(SecKeychainItemCreateFromContent)
KEYCHAIN(SecKeychainItemDelete)
DENIED(AuthorizationCopyRights) DENIED(AuthorizationCreate) DENIED(AuthorizationExecuteWithPrivileges) DENIED(AuthorizationRightGet)
DENIED(AuthorizationRightSet)
PRINTER(PMCopyPageFormat) PRINTER(PMCopyPrintSettings) PRINTER(PMCreatePageFormatWithPMPaper) PRINTER(PMGetAdjustedPageRect)
PRINTER(PMGetAdjustedPaperRect) PRINTER(PMGetOrientation) PRINTER(PMGetPageFormatPaper) PRINTER(PMPageFormatCreateDataRepresentation)
PRINTER(PMPageFormatCreateWithDataRepresentation) PRINTER(PMPaperCreateCustom) PRINTER(PMPaperGetHeight) PRINTER(PMPaperGetMargins)
PRINTER(PMPaperGetPPDPaperName) PRINTER(PMPaperGetWidth) PRINTER(PMPrintSettingsCreateDataRepresentation)
PRINTER(PMPrintSettingsCreateWithDataRepresentation) PRINTER(PMPrinterGetIndexedPrinterResolution) PRINTER(PMPrinterGetPaperList)
PRINTER(PMPrinterGetPrinterResolutionCount) PRINTER(PMSessionBeginCGDocumentNoDialog) PRINTER(PMSessionBeginPageNoDialog)
PRINTER(PMSessionCopyDestinationFormat) PRINTER(PMSessionCopyDestinationLocation) PRINTER(PMSessionGetCGGraphicsContext)
PRINTER(PMSessionGetCurrentPrinter) PRINTER(PMSessionGetDestinationType) PRINTER(PMSessionSetCurrentPMPrinter)
PRINTER(PMSessionSetDestination) PRINTER(PMSessionValidatePageFormat) PRINTER(PMSessionValidatePrintSettings)
DISPLAYLINK(CVDisplayLinkCreateWithCGDisplay) DISPLAYLINK(CVDisplayLinkGetCurrentTime) DISPLAYLINK(CVDisplayLinkSetOutputCallback)
DISPLAYLINK(CVDisplayLinkStart) DISPLAYLINK(CVDisplayLinkStop)
FEEDBACK(FFCreateDevice) FEEDBACK(FFDeviceCreateEffect) FEEDBACK(FFDeviceGetForceFeedbackCapabilities) FEEDBACK(FFIsForceFeedback)
SAYS(-600, GetProcessInformation)          // procNotFound
SAYS(-9870, GetEventParameter)             // eventParameterNotFoundErr
SAYS(-9875, ReceiveNextEvent)              // no event
SAYS(-9874, CallNextEventHandler)          // eventNotHandledErr
SAYS(-50, UCKeyTranslate) SAYS(-50, AECreateAppleEvent) SAYS(-1701, AEGetParamDesc)
SAYS(-10814, LSOpenFromURLSpec) SAYS(-10814, LSSetDefaultHandlerForURLScheme) SAYS(-10814, LSSetDefaultRoleHandlerForContentType)
SAYS(-25205, AXUIElementCopyAttributeValue) SAYS(-25205, AXUIElementCopyAttributeNames) SAYS(-25205, AXUIElementCopyActionNames)
SAYS(-25205, AXUIElementCopyParameterizedAttributeNames) SAYS(-25205, AXUIElementCopyParameterizedAttributeValue)
SAYS(-25200, AXObserverCreateWithInfoCallback)

// One display, number 1 (its size is in MacShim.m).
EX int32_t CGGetOnlineDisplayList(uint32_t room, uint32_t *ids, uint32_t *count) {
    if (ids && room) ids[0] = 1;
    if (count) *count = 1;
    return 0;
}
EX uint32_t CGDisplayIsBuiltin(uint32_t id) { return 1; }
EX float SDL_roundf(float x) { return roundf(x); }
EX bool SDL_GetDisplayUsableBounds(uint32_t id, int *r) { r[0] = r[1] = 0; r[2] = screen_wide; r[3] = screen_tall; return true; }
