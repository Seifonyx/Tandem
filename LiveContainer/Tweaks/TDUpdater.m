//
//  TDUpdater.m
//  Tandem
//
//  The updater (SideStore) renews Tandem, so a fault in it can't be mended by a new Tandem: that would need the very sign-in
//  that is broken. So a newer copy may take its place, in the updater's own container and signed on the phone with Tandem's
//  certificate like every app in here. Apple isn't asked. UpdaterCopy.swift puts it there.
//
#import "TDUpdater.h"
#import "TDUpdaterChoice.h"

static BOOL isCopy = NO;

static long buildOf(NSString *folder) {
    NSDictionary *about = [NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:@"TDUpdater.plist"]];
    id build = about[@"build"];
    return [build isKindOfClass:NSNumber.class] ? [build longValue] : 0;
}

NSString *TDUpdaterPath(NSString *inside, NSString *home) {
    isCopy = NO;
    if (!home.length) return inside;
    NSString *folder = [home stringByAppendingPathComponent:@"TandemUpdater"];
    NSString *copy = [folder stringByAppendingPathComponent:@"SideStoreApp.framework"];
    // counted before it is loaded: one that crashes can't say so
    NSString *tries = [folder stringByAppendingPathComponent:@"starts"];
    long failed = [[NSString stringWithContentsOfFile:tries encoding:NSUTF8StringEncoding error:nil] integerValue];
    long ours = buildOf(inside), newer = buildOf(copy);
    if (!TDUpdaterUsesCopy(ours, newer, failed)) {
        NSLog(@"[Tandem] updater %ld, a copy %ld is left alone (%ld failed starts)", ours, newer, failed);
        return inside;
    }
    NSError *error = nil;
    // without a place to count, one that crashes would be opened for ever
    if (![[NSString stringWithFormat:@"%ld", failed + 1] writeToFile:tries atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        NSLog(@"[Tandem] updater: can't count its starts: %@", error);
        return inside;
    }
    isCopy = YES;
    // it runs on the main queue, so it only comes when the updater is up
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [NSFileManager.defaultManager removeItemAtPath:tries error:nil];
        NSLog(@"[Tandem] updater %ld is up", newer);
    });
    NSLog(@"[Tandem] updater %ld instead of %ld", newer, ours);
    return copy;
}

BOOL TDUpdaterIsCopy(void) { return isCopy; }
