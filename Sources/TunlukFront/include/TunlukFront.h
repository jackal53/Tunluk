#pragma once
#include <sys/types.h>
#include <stdbool.h>

/// Brings only the front window of the process forward (not all of its windows).
/// Uses the public (deprecated) Process Manager API. Returns true on success.
bool TunlukFrontWindowOnly(pid_t pid);
