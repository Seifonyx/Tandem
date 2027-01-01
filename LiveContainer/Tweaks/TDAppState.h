//
//  TDAppState.h
//  Tandem
//
//  What an open app leaves behind for Tandem, in .tandem-state in its container. It is a page of shared memory, so it
//  costs no writing and is still right after iOS ends the app without a word.
//
#ifndef TDAppState_h
#define TDAppState_h

#include <stdint.h>

#define TD_APP_STATE_FILE ".tandem-state"
#define TD_APP_STATE_MAGIC 0x54444131u
#define TD_BAR_HIDDEN 16
#define TD_PLAYER_TOLD 1u
#define TD_PLAYER_WEB 2u
#define TD_PLAYER_REFUSED 4u

typedef struct {
    uint32_t magic;
    int32_t pid;
    /// Files iOS was told may stay locked while the app is paused.
    uint32_t marked;
    /// 1 while the app says that it is playing something.
    uint32_t playing;
    /// Seconds since 1970: the last sign of life (every 3 seconds), and when it was last told Tandem left the screen.
    double alive;
    double background;
    /// How it wants the clock and battery: 0 when it can't be told, else 1 for light or 3 for dark (as UIStatusBarStyle),
    /// plus TD_BAR_HIDDEN.
    uint32_t bar;
    /// 1 once the app has a screen of its own up. Until then Tandem shows its icon and name.
    uint32_t ready;
    /// Written by Tandem: 1 while the app is open behind another one.
    uint32_t hidden;
    /// Whether iOS knows that a tap on what it plays opens Tandem (TD_PLAYER_...).
    uint32_t player;
    /// Seconds of processor time it has used since it was opened.
    double work;
    /// How it started, in seconds since 1970: iOS made its process, Tandem's part in it ran, the app was loaded with its tweaks, its first
    /// screen was up. 0 while it isn't that far.
    double born, begun, loaded, drawn;
    /// What iOS counts as its memory, in MB: the largest go first when it runs short.
    uint32_t memory;
    uint32_t unused;
} TDAppState;

#endif
