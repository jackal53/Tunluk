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
