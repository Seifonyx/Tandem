//
//  TDWidgetFeed.m
//  Tandem
//
//  In every open app: writes down what the app tells iOS anyway (what it plays, its shortcuts, its alerts, its unread
//  number), takes a picture of the part of its screen that was chosen for a widget, and does what a widget's button asks.
//  WidgetShared/WidgetRules.swift says what each file is.
//
//  Everything here runs on the main queue, unless it says otherwise.
//
@import UIKit;
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <notify.h>
#import "TDWidgetFeed.h"

static const char *const TDChanged = "io.github.seifonyx.tandem.widgets";
static const char *const TDCommand = "io.github.seifonyx.tandem.widgets.command";

static NSString *place, *home;
static NSMutableDictionary *feed;
static NSDictionary *written;
static double writtenAt;
static NSArray<UIApplicationShortcutItem *> *dynamicItems;
static dispatch_source_t feedTimer;

static double now(void) { return NSDate.date.timeIntervalSince1970; }
static NSString *pathOf(NSString *name) { return [place stringByAppendingPathComponent:name]; }
static NSString *text(id value) {
    if(![value isKindOfClass:NSString.class] || ![value length]) return nil;
    NSString *string = value;
    return string.length <= 400 ? string : [string substringWithRange:[string rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 400)]];
}
static NSNumber *number(id value) { return [value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]) ? value : nil; }

/// The last thing that went wrong, for finding out later why a button did nothing.
static void note(NSString *what) {
    [[NSString stringWithFormat:@"%@ %@\n", NSDate.date, what] writeToFile:pathOf(@"problem.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

/// Asked before anything is written: the folder can go while the app is open.
static BOOL mayWrite(void) {
    static NSDate *seen;
    static BOOL answer;
    NSDate *date = [NSFileManager.defaultManager attributesOfItemAtPath:pathOf(@"app.json") error:nil].fileModificationDate;
    if(!date) {
        seen = nil;
        return NO;
    }
    if(![date isEqual:seen]) {
        seen = date;
        NSData *data = [NSData dataWithContentsOfFile:pathOf(@"app.json")];
        NSDictionary *app = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        // another copy of the app, with other data, stays out of the widget
        NSString *container = [app isKindOfClass:NSDictionary.class] ? text(app[@"container"]) : nil;
        answer = app && (!container || [container isEqualToString:home]);
        // Tandem made the folder anew: all of it is wanted again
        written = nil;
    }
    return answer;
}

static void writeFeed(void) {
    BOOL isPlaying = [feed[@"song"][@"isPlaying"] boolValue];
    BOOL isNew = ![feed isEqual:written];
    if(!isNew && !(isPlaying && now() - writtenAt > 60)) return;
    writtenAt = now();
    NSMutableDictionary *all = feed.mutableCopy;
    all[@"time"] = @(writtenAt);
    NSData *data = [NSJSONSerialization isValidJSONObject:all] ? [NSJSONSerialization dataWithJSONObject:all options:0 error:nil] : nil;
    if(![data writeToFile:pathOf(@"feed.json") options:NSDataWritingAtomic error:nil]) return;
    written = feed.copy;
    if(isNew) notify_post(TDChanged);
}

#pragma mark - what it plays

@protocol TDArtwork
- (UIImage *)imageWithSize:(CGSize)size;
@end

static NSData *smallPicture(UIImage *image, CGFloat side) {
    if(image.size.width < 1 || image.size.height < 1) return nil;
    CGFloat scale = MIN(1, side / MAX(image.size.width, image.size.height));
    CGSize size = CGSizeMake(round(image.size.width * scale), round(image.size.height * scale));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = YES;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] JPEGDataWithCompressionQuality:0.8 actions:^(UIGraphicsImageRendererContext *context) {
        [image drawInRect:CGRectMake(0, 0, size.width, size.height)];
    }];
}

static void readCover(id artwork, NSString *title) {
    static __weak id seen;
    static NSString *of;
    static double at;
    static NSData *last;
    if(!artwork) {
        [feed removeObjectForKey:@"cover"];
        seen = nil;
        return;
    }
    BOOL isSameSong = [of isEqualToString:title];
    if(artwork == seen && isSameSong && written) return;
    // some apps make it anew every time they are asked
    if(isSameSong && written && feed[@"cover"] && now() - at < 10) return;
    seen = artwork;
    of = title;
    at = now();
    UIImage *image = [artwork respondsToSelector:@selector(imageWithSize:)] ? [(id<TDArtwork>)artwork imageWithSize:CGSizeMake(320, 320)] : nil;
    NSData *data = image ? smallPicture(image, 320) : nil;
    if(!data) {
        [feed removeObjectForKey:@"cover"];
    } else if(![data isEqualToData:last] || !feed[@"cover"] || !written) {
        last = data;
        if([data writeToFile:pathOf(@"cover.jpg") options:NSDataWritingAtomic error:nil]) feed[@"cover"] = NSUUID.UUID.UUIDString;
    }
}

static void readSong(void) {
    // nothing is loaded for it: an app without MediaPlayer plays nothing iOS knows of
    Class type = NSClassFromString(@"MPNowPlayingInfoCenter");
    id center = type ? [type valueForKey:@"defaultCenter"] : nil;
    NSDictionary *info = [center valueForKey:@"nowPlayingInfo"];
    NSString *title = [info isKindOfClass:NSDictionary.class] ? text(info[@"title"]) : nil;
    if(!title) {
        [feed removeObjectForKey:@"song"];
        readCover(nil, nil);
        return;
    }
    NSNumber *rate = number(info[@"MPNowPlayingInfoPropertyPlaybackRate"]);
    // a comparison alone would be written as 1 or 0, which isn't true or false in the file
    BOOL isPlaying = rate ? rate.doubleValue > 0 : [[center valueForKey:@"playbackState"] integerValue] == 1;
    NSMutableDictionary *song = [@{ @"title": title, @"isPlaying": isPlaying ? @YES : @NO } mutableCopy];
    song[@"artist"] = text(info[@"artist"]);
    song[@"album"] = text(info[@"albumTitle"]);
    song[@"duration"] = number(info[@"playbackDuration"]);
    song[@"elapsed"] = number(info[@"MPNowPlayingInfoPropertyElapsedPlaybackTime"]);
    // the app says how far it is only now and then, and iOS counts on from there
    NSMutableDictionary *last = [feed[@"song"] mutableCopy];
    NSNumber *since = last[@"at"];
    [last removeObjectForKey:@"at"];
    song[@"at"] = [last isEqual:song] && since ? since : @(now());
    feed[@"song"] = song;
    readCover(info[@"artwork"], title);
}

#pragma mark - play, pause and skip

/// What the app wants done when a button on the lock screen or the earphones is pressed.
@interface TDPlayHandler : NSObject
@property(nonatomic, copy) NSInteger (^block)(id event);
@property(nonatomic, weak) id target;
@property(nonatomic) SEL action;
@property(nonatomic, weak) id token;
@end
@implementation TDPlayHandler
@end

static NSMapTable<id, NSMutableArray<TDPlayHandler *> *> *playHandlers;
/// One of the two ways to add a handler may be made with the other: only what the app itself says counts.
static _Thread_local BOOL isInside;

/// From any queue.
static void remember(id command, TDPlayHandler *handler) {
    @synchronized(playHandlers) {
        NSMutableArray *list = [playHandlers objectForKey:command];
        if(!list) [playHandlers setObject:list = [NSMutableArray array] forKey:command];
        [list addObject:handler];
    }
}

static void forget(id command, id target) {
    @synchronized(playHandlers) {
        NSMutableArray<TDPlayHandler *> *list = [playHandlers objectForKey:command];
        for(TDPlayHandler *handler in list.copy) if(!target || handler.target == target || handler.token == target) [list removeObject:handler];
    }
}

static void hearPlayHandlers(void) {
    if(!dlopen("/System/Library/Frameworks/MediaPlayer.framework/MediaPlayer", RTLD_LAZY)) return;
    Class type = NSClassFromString(@"MPRemoteCommand");
    playHandlers = [NSMapTable strongToStrongObjectsMapTable];

    SEL withHandler = NSSelectorFromString(@"addTargetWithHandler:"), withAction = NSSelectorFromString(@"addTarget:action:"), remove = NSSelectorFromString(@"removeTarget:");
    Method method = class_getInstanceMethod(type, withHandler);
    if(method) {
        id (*before)(id, SEL, id) = (void *)method_getImplementation(method);
        method_setImplementation(method, imp_implementationWithBlock(^id(id command, NSInteger (^block)(id)) {
            BOOL isOutside = !isInside;
            isInside = YES;
            id token = before(command, withHandler, block);
            if(isOutside) isInside = NO;
            if(isOutside && block) {
                TDPlayHandler *handler = [TDPlayHandler new];
                handler.block = block;
                handler.token = token;
                remember(command, handler);
            }
            return token;
        }));
    }
    method = class_getInstanceMethod(type, withAction);
    if(method) {
        void (*before)(id, SEL, id, SEL) = (void *)method_getImplementation(method);
        method_setImplementation(method, imp_implementationWithBlock(^(id command, id target, SEL action) {
            BOOL isOutside = !isInside;
            isInside = YES;
            before(command, withAction, target, action);
            if(isOutside) isInside = NO;
            if(isOutside && target && action) {
                TDPlayHandler *handler = [TDPlayHandler new];
                handler.target = target;
                handler.action = action;
                remember(command, handler);
            }
        }));
    }
    method = class_getInstanceMethod(type, remove);
    if(method) {
        void (*before)(id, SEL, id) = (void *)method_getImplementation(method);
        method_setImplementation(method, imp_implementationWithBlock(^(id command, id target) {
            forget(command, target);
            before(command, remove, target);
        }));
    }
}

/// NO when the app has nothing for it (yet).
static BOOL press(NSString *name) {
    id center = [NSClassFromString(@"MPRemoteCommandCenter") valueForKey:@"sharedCommandCenter"];
    id command = [center valueForKey:name];
    if(!command || !playHandlers) {
        note([NSString stringWithFormat:@"%@: command %d, handlers %d", name, command != nil, playHandlers != nil]);
        return NO;
    }
    NSArray<TDPlayHandler *> *list;
    @synchronized(playHandlers) { list = [[playHandlers objectForKey:command] copy]; }
    // it can't be made with init outside MediaPlayer; an app hardly looks at more than its command
    id event = [NSClassFromString(@"MPRemoteCommandEvent") alloc];
    @try { [event setValue:command forKey:@"command"]; } @catch(NSException *exception) { note(exception.reason); }
    BOOL isDone = NO;
    for(TDPlayHandler *handler in list) {
        if(handler.block) {
            handler.block(event);
            isDone = YES;
        } else if([handler.target respondsToSelector:handler.action]) {
            ((NSInteger (*)(id, SEL, id))objc_msgSend)(handler.target, handler.action, event);
            isDone = YES;
        }
    }
    if(!isDone) note([NSString stringWithFormat:@"%@: %lu handlers, none could be asked", name, (unsigned long)list.count]);
    return isDone;
}

static BOOL control(NSString *what) {
    BOOL isPlaying = [feed[@"song"][@"isPlaying"] boolValue];
    if([what isEqualToString:@"next"]) return press(@"nextTrackCommand");
    if([what isEqualToString:@"previous"]) return press(@"previousTrackCommand");
    if([what isEqualToString:@"play"]) return isPlaying || press(@"playCommand") || press(@"togglePlayPauseCommand");
    return press(isPlaying ? @"pauseCommand" : @"playCommand") || press(@"togglePlayPauseCommand");
}

#pragma mark - its shortcuts

/// The ones in its Info.plist first, like iOS.
static NSArray<UIApplicationShortcutItem *> *shortcuts(NSArray **symbols) {
    NSMutableArray *items = [NSMutableArray array], *icons = [NSMutableArray array];
    NSArray *fixed = [NSBundle.mainBundle objectForInfoDictionaryKey:@"UIApplicationShortcutItems"];
    for(NSDictionary *item in [fixed isKindOfClass:NSArray.class] ? fixed : @[]) {
        NSString *type = text(item[@"UIApplicationShortcutItemType"]), *title = text(item[@"UIApplicationShortcutItemTitle"]);
        if(!type || !title) continue;
        title = [NSBundle.mainBundle localizedStringForKey:title value:title table:@"InfoPlist"];
        [items addObject:[[UIApplicationShortcutItem alloc] initWithType:type localizedTitle:title localizedSubtitle:nil icon:nil userInfo:item[@"UIApplicationShortcutItemUserInfo"]]];
        [icons addObject:text(item[@"UIApplicationShortcutItemIconSymbolName"]) ?: @""];
    }
    for(UIApplicationShortcutItem *item in dynamicItems) {
        [items addObject:item];
        [icons addObject:@""];
    }
    if(symbols) *symbols = icons;
    return items;
}

static void readShortcuts(void) {
    NSArray *symbols;
    NSMutableArray *list = [NSMutableArray array];
    NSArray<UIApplicationShortcutItem *> *items = shortcuts(&symbols);
    for(NSUInteger i = 0; i < MIN(items.count, 6u); i++) {
        NSMutableDictionary *one = [@{ @"type": items[i].type, @"title": items[i].localizedTitle } mutableCopy];
        if([symbols[i] length]) one[@"symbol"] = symbols[i];
        [list addObject:one];
    }
    feed[@"shortcuts"] = list;
}

static BOOL performShortcut(NSString *type) {
    UIApplication *application = UIApplication.sharedApplication;
    if(application.applicationState != UIApplicationStateActive) return NO;
    UIApplicationShortcutItem *found;
    for(UIApplicationShortcutItem *item in shortcuts(nil)) if([item.type isEqualToString:type]) found = item;
    if(!found) return NO;
    void (^done)(BOOL) = ^(BOOL isDone) {};
    for(UIScene *scene in application.connectedScenes) {
        id<UIWindowSceneDelegate> delegate = (id)scene.delegate;
        if([scene isKindOfClass:UIWindowScene.class] && [delegate respondsToSelector:@selector(windowScene:performActionForShortcutItem:completionHandler:)]) {
            [delegate windowScene:(UIWindowScene *)scene performActionForShortcutItem:found completionHandler:done];
            return YES;
        }
    }
    if([application.delegate respondsToSelector:@selector(application:performActionForShortcutItem:completionHandler:)]) {
        [application.delegate application:application performActionForShortcutItem:found completionHandler:done];
        return YES;
    }
    return NO;
}

#pragma mark - its alerts and its unread number

/// Calls `after` when the method is called, with its first value. The method goes on as it was.
static void hear(Class type, SEL selector, BOOL isNumber, void (^after)(id value)) {
    Method method = type ? class_getInstanceMethod(type, selector) : NULL;
    if(!method) return;
    IMP old = method_getImplementation(method);
    // a second value is a completion block
    BOOL hasSecond = method_getNumberOfArguments(method) > 3;
    id block;
    if(isNumber && hasSecond) block = ^(id me, NSInteger value, id second) { ((void (*)(id, SEL, NSInteger, id))old)(me, selector, value, second); after(@(value)); };
    else if(isNumber) block = ^(id me, NSInteger value) { ((void (*)(id, SEL, NSInteger))old)(me, selector, value); after(@(value)); };
    else if(hasSecond) block = ^(id me, id value, id second) { ((void (*)(id, SEL, id, id))old)(me, selector, value, second); after(value); };
    else block = ^(id me, id value) { ((void (*)(id, SEL, id))old)(me, selector, value); after(value); };
    method_setImplementation(method, imp_implementationWithBlock(block));
}

static void hearAlerts(void) {
    void (^badge)(id) = ^(id value) {
        dispatch_async(dispatch_get_main_queue(), ^{ feed[@"badge"] = @(MAX(0, [value integerValue])); });
    };
    Class center = NSClassFromString(@"UNUserNotificationCenter");
    hear(UIApplication.class, @selector(setApplicationIconBadgeNumber:), YES, badge);
    hear(center, NSSelectorFromString(@"setBadgeCount:withCompletionHandler:"), YES, badge);
    hear(UIApplication.class, @selector(setShortcutItems:), NO, ^(NSArray *items) {
        dispatch_async(dispatch_get_main_queue(), ^{ dynamicItems = [items copy]; });
    });
    hear(center, NSSelectorFromString(@"addNotificationRequest:withCompletionHandler:"), NO, ^(id request) {
        id content = [request valueForKey:@"content"], trigger = [request valueForKey:@"trigger"];
        NSString *body = text([content valueForKey:@"body"]), *title = text([content valueForKey:@"title"]) ?: body;
        NSNumber *unread = number([content valueForKey:@"badge"]);
        NSDate *date = [trigger respondsToSelector:NSSelectorFromString(@"nextTriggerDate")] ? [trigger valueForKey:@"nextTriggerDate"] : nil;
        // one that waits for a place, say: nobody knows when
        if(!title || (trigger && !date)) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            double at = date ? date.timeIntervalSince1970 : now(), other = [feed[@"alert"][@"at"] doubleValue];
            // of several that are still to come, the next one
            if(other > now() && at > other) return;
            NSMutableDictionary *alert = [@{ @"title": title, @"at": @(at) } mutableCopy];
            if(![title isEqualToString:body]) alert[@"body"] = body;
            feed[@"alert"] = alert;
            if(unread && at <= now()) feed[@"badge"] = @(MAX(0, unread.integerValue));
        });
    });
}

#pragma mark - pictures of its screen

static UIWindow *window(void) {
    UIWindow *found;
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if(![scene isKindOfClass:UIWindowScene.class]) continue;
        for(UIWindow *one in ((UIWindowScene *)scene).windows) {
            if(one.hidden || !one.rootViewController) continue;
            if(!found || one.isKeyWindow) found = one;
        }
    }
    return found;
}

/// `part` in fractions of the screen.
static NSData *picture(CGRect part, CGFloat longest) {
    UIWindow *screen = window();
    CGSize all = screen.bounds.size;
    CGRect area = CGRectMake(part.origin.x * all.width, part.origin.y * all.height, part.size.width * all.width, part.size.height * all.height);
    if(!screen || area.size.width < 8 || area.size.height < 8) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = MIN(screen.screen.scale, longest / MAX(area.size.width, area.size.height));
    format.opaque = YES;
    __block BOOL isDrawn = NO;
    NSData *data = [[[UIGraphicsImageRenderer alloc] initWithSize:area.size format:format] JPEGDataWithCompressionQuality:0.85 actions:^(UIGraphicsImageRendererContext *context) {
        isDrawn = [screen drawViewHierarchyInRect:CGRectMake(-area.origin.x, -area.origin.y, all.width, all.height) afterScreenUpdates:NO];
    }];
    return isDrawn ? data : nil;
}

static void takePiece(BOOL isDue) {
    static double at;
    static NSData *last;
    if(!isDue && now() - at < 30) return;
    if(UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    // not while something is being scrolled: it would be felt
    if([NSRunLoop.mainRunLoop.currentMode isEqualToString:UITrackingRunLoopMode]) return;
    NSData *file = [NSData dataWithContentsOfFile:pathOf(@"piece.json")];
    NSDictionary *part = file ? [NSJSONSerialization JSONObjectWithData:file options:0 error:nil] : nil;
    at = now();
    if(![part isKindOfClass:NSDictionary.class]) return;
    CGRect area = CGRectMake([number(part[@"x"]) doubleValue], [number(part[@"y"]) doubleValue], [number(part[@"width"]) doubleValue], [number(part[@"height"]) doubleValue]);
    NSData *data = picture(CGRectIntersection(area, CGRectMake(0, 0, 1, 1)), 900);
    // the same picture again, unless Tandem took the old one away
    if(!data || ([data isEqualToData:last] && [NSFileManager.defaultManager fileExistsAtPath:pathOf(@"piece.jpg")])) return;
    last = data;
    if([data writeToFile:pathOf(@"piece.jpg") options:NSDataWritingAtomic error:nil]) notify_post(TDChanged);
}

#pragma mark - commands

static void look(void);

/// An app that was just opened isn't ready at once: tried again for 15 seconds.
static void attempt(NSString *what, int left) {
    BOOL isDone = NO;
    @try {
        if([what isEqualToString:@"screen"]) {
            NSData *data = picture(CGRectMake(0, 0, 1, 1), 1600);
            isDone = [data writeToFile:pathOf(@"screen.jpg") options:NSDataWritingAtomic error:nil];
        } else if([what hasPrefix:@"shortcut:"]) {
            isDone = performShortcut([what substringFromIndex:9]);
        } else {
            isDone = control(what);
        }
    } @catch(NSException *exception) {
        note([NSString stringWithFormat:@"%@: %@", what, exception.reason]);
        return;
    }
    BOOL isSkip = [what isEqualToString:@"next"] || [what isEqualToString:@"previous"] || [what isEqualToString:@"toggle"];
    if(!isDone && left > 0 && !isSkip) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ attempt(what, left - 1); });
    } else {
        // the widget looks again about a second after a button was pressed
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{ look(); });
    }
}

static void obey(void) {
    NSData *data = [NSData dataWithContentsOfFile:pathOf(@"command.json")];
    if(!data || !mayWrite()) return;
    [NSFileManager.defaultManager removeItemAtPath:pathOf(@"command.json") error:nil];
    NSDictionary *command = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if(![command isKindOfClass:NSDictionary.class] || fabs(now() - [number(command[@"at"]) doubleValue]) > 60) return;
    NSString *what = text(command[@"what"]);
    if(what) attempt(what, 30);
}

/// A card the app wrote for itself.
static void readCard(void) {
    static NSDate *seen;
    static BOOL hasLooked;
    NSString *file = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/TandemWidget.json"];
    NSDate *date = [NSFileManager.defaultManager attributesOfItemAtPath:file error:nil].fileModificationDate;
    if(hasLooked && written && (date == seen || [date isEqual:seen])) return;
    hasLooked = YES;
    seen = date;
    NSData *data = date ? [NSData dataWithContentsOfFile:file] : nil;
    if(data.length && data.length < 64 * 1024) [data writeToFile:pathOf(@"card.json") options:NSDataWritingAtomic error:nil];
    else if(![NSFileManager.defaultManager removeItemAtPath:pathOf(@"card.json") error:nil]) return;
    notify_post(TDChanged);
}

static void look(void) {
    @try {
        if(!mayWrite()) return;
        obey();
        readSong();
        readShortcuts();
        readCard();
        writeFeed();
        takePiece(NO);
    } @catch(NSException *exception) {}
}

BOOL TDWidgetFeedMayStart(NSString *folder) {
    place = folder;
    NSFileManager *manager = NSFileManager.defaultManager;
    if(![manager fileExistsAtPath:pathOf(@"app.json")]) return NO;
    NSString *mark = pathOf(@"starting");
    if([manager fileExistsAtPath:mark]) {
        [manager removeItemAtPath:mark error:nil];
        note(@"closed right after its last start: this time without the widget's helper");
        return NO;
    }
    if(![NSData.data writeToFile:mark atomically:NO]) return NO;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [NSFileManager.defaultManager removeItemAtPath:mark error:nil];
    });
    return YES;
}

void TDWidgetFeedStart(NSString *folder, NSString *container, BOOL playsSound) {
    place = folder;
    home = container;
    // what it said last time still holds until it says something else
    NSData *data = [NSData dataWithContentsOfFile:pathOf(@"feed.json")];
    NSDictionary *last = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    feed = [NSMutableDictionary dictionary];
    if([last isKindOfClass:NSDictionary.class]) {
        feed[@"badge"] = number(last[@"badge"]);
        if([last[@"alert"] isKindOfClass:NSDictionary.class]) feed[@"alert"] = last[@"alert"];
    }
    if(playsSound) hearPlayHandlers();
    hearAlerts();

    int token;
    notify_register_dispatch(TDCommand, &token, dispatch_get_main_queue(), ^(int ignored) {
        if(mayWrite()) obey();
    });
    for(NSString *name in @[UISceneWillDeactivateNotification, UIApplicationWillResignActiveNotification]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            @try { if(mayWrite()) takePiece(YES); } @catch(NSException *exception) {}
        }];
    }
    feedTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(feedTimer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), 2 * NSEC_PER_SEC, NSEC_PER_SEC / 2);
    dispatch_source_set_event_handler(feedTimer, ^{ @autoreleasepool { look(); } });
    dispatch_resume(feedTimer);
}
