//
//  TDStatusBar.m
//  Tandem
//
//  Tells Tandem how the app wants the clock and battery at the top. iOS can't be asked: Tandem turns the app's own status
//  bar off (its screen has one already), and from then on every app is said to hide it. So the app's screen is asked,
//  the way iOS would. UIKit is only looked up: this is loaded before the app.
//
//  It also says when the app has its first screen up, so that Tandem can take the app's icon and name away.
//
@import Foundation;
#include "TDAppState.h"

@protocol TDScreen
- (id<TDScreen>)childViewControllerForStatusBarStyle;
- (id<TDScreen>)childViewControllerForStatusBarHidden;
- (id<TDScreen>)presentedViewController;
- (NSInteger)modalPresentationStyle;
- (BOOL)modalPresentationCapturesStatusBarAppearance;
- (BOOL)isBeingDismissed;
- (NSInteger)preferredStatusBarStyle;
- (BOOL)prefersStatusBarHidden;
@end

static dispatch_source_t barTimer;

static id<TDScreen> topScreen(id application) {
    id found = nil;
    for(id scene in [application valueForKey:@"connectedScenes"]) {
        if(![scene isKindOfClass:NSClassFromString(@"UIWindowScene")]) continue;
        for(id window in [scene valueForKey:@"windows"]) {
            if([[window valueForKey:@"hidden"] boolValue] || ![window valueForKey:@"rootViewController"]) continue;
            BOOL isKey = [[window valueForKey:@"keyWindow"] boolValue];
            if(!found || isKey) found = [window valueForKey:@"rootViewController"];
            if(isKey) break;
        }
    }
    id<TDScreen> screen = found;
    // only a screen that covers everything has a say, or one that asks for it
    for(id<TDScreen> next = screen.presentedViewController; next && !next.isBeingDismissed; next = next.presentedViewController) {
        if(next.modalPresentationStyle == 0 || next.modalPresentationCapturesStatusBarAppearance) screen = next;
    }
    return screen;
}

static uint32_t wanted(id<TDScreen> top) {
    // an app of the old kind sets it itself; what it set can't be read while its bar is off
    NSNumber *byScreen = [NSBundle.mainBundle objectForInfoDictionaryKey:@"UIViewControllerBasedStatusBarAppearance"];
    if(!top || (byScreen && !byScreen.boolValue)) return 0;

    id<TDScreen> style = top, hidden = top;
    for(id<TDScreen> next; (next = style.childViewControllerForStatusBarStyle) && next != style;) style = next;
    for(id<TDScreen> next; (next = hidden.childViewControllerForStatusBarHidden) && next != hidden;) hidden = next;
    NSInteger asked = style.preferredStatusBarStyle;
    // "whatever fits": light on an app that is dark, also when the iPhone isn't
    if(asked != 1 && asked != 3) asked = [[(id)style valueForKeyPath:@"traitCollection.userInterfaceStyle"] integerValue] == 2 ? 1 : 3;
    return (uint32_t)asked | (hidden.prefersStatusBarHidden ? TD_BAR_HIDDEN : 0);
}

void TDStatusBarStart(TDAppState *state) {
    if(!state) return;
    barTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    __block uint64_t pace = NSEC_PER_SEC / 20;
    __block int looks = 0, seen = 0;
    dispatch_source_set_timer(barTimer, dispatch_time(DISPATCH_TIME_NOW, pace), pace, pace / 5);
    dispatch_source_set_event_handler(barTimer, ^{ @autoreleasepool {
        looks++;
        @try {
            id<TDScreen> top = topScreen([NSClassFromString(@"UIApplication") valueForKey:@"sharedApplication"]);
            // the second time: it has been drawn by then. Nothing is asked of the app before
            if(top && ++seen > 1 && !state->ready) {
                state->drawn = NSDate.date.timeIntervalSince1970;
                state->ready = 1;
            }
            if(state->ready) state->bar = wanted(top);
        } @catch(NSException *exception) {
            state->bar = 0;
        }
        // often while the app starts (10 seconds at most), hardly ever while nobody sees it
        uint64_t next = !state->ready && looks < 200 ? NSEC_PER_SEC / 20 : state->hidden ? 2 * NSEC_PER_SEC : NSEC_PER_SEC / 2;
        if(next != pace) {
            pace = next;
            dispatch_source_set_timer(barTimer, dispatch_time(DISPATCH_TIME_NOW, pace), pace, pace / 5);
        }
    } });
    dispatch_resume(barTimer);
}
