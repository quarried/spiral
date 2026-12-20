#pragma once

#include <sys/resource.h>

namespace spiral {
// Enumerating a cloud placeholder can otherwise block every scan worker waiting
// for a download. Restore the caller's policies on reusable dispatch threads.
class LocalIO {
    struct Policy {
        int type, previous;
        Policy(int type, int value) : type(type), previous(getiopolicy_np(type, IOPOL_SCOPE_THREAD)) {
            if (previous == value || previous < 0 || setiopolicy_np(type, IOPOL_SCOPE_THREAD, value))
                previous = -1;
        }
        ~Policy() {
            if (previous >= 0) setiopolicy_np(type, IOPOL_SCOPE_THREAD, previous);
        }
    };
    Policy download{IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_MATERIALIZE_DATALESS_FILES_OFF};
    Policy accessTime{IOPOL_TYPE_VFS_ATIME_UPDATES, IOPOL_ATIME_UPDATES_OFF};

  public:
    LocalIO() = default;
    LocalIO(const LocalIO &) = delete;
    LocalIO &operator=(const LocalIO &) = delete;
};
}
