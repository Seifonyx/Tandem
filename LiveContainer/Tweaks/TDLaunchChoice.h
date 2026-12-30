//
//  TDLaunchChoice.h
//  Tandem
//
//  An app opened by a shortcut or the share sheet while Tandem isn't running was started in place of Tandem (LiveContainer's
//  way, for speed): then there is no switch button, and no other app beside it. In full screen mode Tandem starts instead, and
//  the link that comes with it opens the app inside.
//
#ifndef TDLaunchChoice_h
#define TDLaunchChoice_h

#include <stdbool.h>

/// - mode: LCMultitaskMode, -1 when it was never chosen (then it is full screen, StageManager.registerDefaults).
/// - multitasks: LCLaunchInMultitaskMode, -1 when it was never chosen (then it is on).
/// - ofApp: the app's own choice, MultitaskSpecified: 0 none, 1 never, 2 always.
static inline bool TDOpensInTandem(long mode, long multitasks, long ofApp, bool isClassic) {
    if (isClassic || (mode != -1 && mode != 2) || ofApp == 1) return false;
    return ofApp == 2 || multitasks != 0;
}

#endif
