#include "TunlukFront.h"
#include <ApplicationServices/ApplicationServices.h>

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
bool TunlukFrontWindowOnly(pid_t pid) {
    ProcessSerialNumber psn = {0, 0};
    if (GetProcessForPID(pid, &psn) != noErr) return false;
    return SetFrontProcessWithOptions(&psn, kSetFrontProcessFrontWindowOnly) == noErr;
}
#pragma clang diagnostic pop

int TunlukControlScope(const char *bundleID) {
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270300
    if (__builtin_available(macOS 27.3, *)) {
        CFStringRef target = bundleID ? CFStringCreateWithCString(NULL, bundleID, kCFStringEncodingUTF8)
                                      : kAXTrustedCheckTargetAllApplications;
        if (!target) return 0;
        const void *keys[] = { kAXTrustedCheckOptionTargetBundleIdentifier };
        const void *values[] = { target };
        CFDictionaryRef options = CFDictionaryCreate(NULL, keys, values, 1,
                                                     &kCFTypeDictionaryKeyCallBacks,
                                                     &kCFTypeDictionaryValueCallBacks);
        if (bundleID) CFRelease(target);
        if (!options) return 0;
        bool allowed = AXIsProcessTrustedWithOptions(options);
        CFRelease(options);
        return allowed ? 1 : 0;
    }
#endif
    return -1;
}

int TunlukRequestControl(CFArrayRef bundleIDs) {
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270300
    if (__builtin_available(macOS 27.3, *)) {
        const CFIndex count = CFArrayGetCount(bundleIDs);
        if (!count) return -1;
        for (CFIndex i = 0; i < count; ++i) {
            CFStringRef id = CFArrayGetValueAtIndex(bundleIDs, i);
            if (!id || CFGetTypeID(id) != CFStringGetTypeID() ||
                CFStringGetLength(id) == 0 || CFEqual(id, kAXTrustedCheckTargetAllApplications)) {
                return -1;
            }
        }
        const void *keys[] = { kAXTrustedCheckOptionTargetBundleIdentifier, kAXTrustedCheckOptionPrompt };
        const void *values[] = { bundleIDs, kCFBooleanTrue };
        CFDictionaryRef options = CFDictionaryCreate(NULL, keys, values, 2,
                                                     &kCFTypeDictionaryKeyCallBacks,
                                                     &kCFTypeDictionaryValueCallBacks);
        if (!options) return -1;
        Boolean allowed = AXIsProcessTrustedWithOptions(options);
        CFRelease(options);
        return allowed ? 1 : 0;
    }
#endif
    return -1;
}
