//
//  TDUpdaterChoice.h
//  Tandem
//
//  Which updater is opened: the one inside Tandem, or a newer copy. Plain C, so ci/tests can run it on a Mac.
//
#ifndef TDUpdaterChoice_h
#define TDUpdaterChoice_h

#include <stdbool.h>

/// A copy that didn't come up this often is left alone until a newer one is there.
#define TD_UPDATER_TRIES 2

/// The numbers are builds of the updater; 0 when there is none.
static inline bool TDUpdaterUsesCopy(long inside, long copy, long failedStarts) {
    return copy > 0 && copy > inside && failedStarts < TD_UPDATER_TRIES;
}

#endif
