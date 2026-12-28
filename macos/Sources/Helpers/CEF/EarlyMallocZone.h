#pragma once

/// Lets Chromium take over `malloc` later without a moment in which `free`
/// fails. Call once, before the process has a second thread. If there is one
/// already, this does nothing: installing takes the system zone out for a
/// moment too, so it would crash at launch what loading CEF only might later.
/// `GHOSTTIES_NO_EARLY_MALLOC_ZONE=1` in the environment turns it off.
///
/// Does nothing if the system zone is older than version 16, so on macOS 13 and
/// 14: a mistake here can crash every `fork`, so every terminal, and no CI
/// machine runs those to check it on.
///
/// Loading the CEF framework makes Chromium's allocator the default malloc
/// zone. To get in front, it takes the system zone out of the list and puts it
/// back. Any thread that frees or resizes memory in between aborts the app:
/// "pointer being freed was not allocated". No Chromium switch turns this off,
/// as it happens while the library loads.
///
/// Chromium skips that step if it finds a stand-in zone at the front, which it
/// swaps for its own. Chrome installs one first thing in `main`. This is a port
/// of that function: `EarlyMallocZoneRegistration` in Chromium's
/// base/allocator/early_zone_registration_apple.cc. Until CEF loads, if it ever
/// does, the stand-in passes every call to the system zone.
#ifdef __cplusplus
extern "C"
#endif
void GhosttiesInstallEarlyMallocZone(void);
