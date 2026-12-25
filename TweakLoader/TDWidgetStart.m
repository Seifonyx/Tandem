//
//  TDWidgetStart.m
//  Tandem
//
//  Starts TDWidgetFeed in every open app. Apart from it, so that ci/harness can run the feed in an app of its own.
//
@import UIKit;
#import "../LiveContainer/utils.h"
#import "TDWidgetFeed.h"

__attribute__((constructor))
static void startWidgetFeed(void) {
    if(!NSUserDefaults.lcGuestAppId || NSUserDefaults.isSideStore || !NSUserDefaults.lcAppGroupPath) return;
    NSString *name = NSBundle.mainBundle.bundlePath.lastPathComponent;
    const char *home = getenv("HOME");
    if(!name.length || !home) return;
    NSString *folder = [[NSUserDefaults.lcAppGroupPath stringByAppendingPathComponent:@"Tandem/Widgets"] stringByAppendingPathComponent:name];
    if(!TDWidgetFeedMayStart(folder)) return;
    NSArray *modes = [NSBundle.mainBundle objectForInfoDictionaryKey:@"UIBackgroundModes"];
    TDWidgetFeedStart(folder, @(home).lastPathComponent, [modes isKindOfClass:NSArray.class] && [modes containsObject:@"audio"]);
}
