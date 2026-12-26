#pragma once
#include <sys/types.h>
#include <stdbool.h>
#include <ApplicationServices/ApplicationServices.h>

/// Brings only the front window of the process forward (not all of its windows).
/// Uses the public (deprecated) Process Manager API. Returns true on success.
bool TunlukFrontWindowOnly(pid_t pid);

/// Silent scope check. NULL means all applications. Returns -1 on legacy SDK/OS.
int TunlukControlScope(const char * _Nullable bundleID);

/// Request control only for explicitly chosen apps. Returns -1 if unsupported or invalid.
/// A zero result is asynchronous, not a definitive refusal.
int TunlukRequestControl(CFArrayRef _Nonnull bundleIDs);
