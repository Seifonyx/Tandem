//
//  TDNowPlaying.m
//  Tandem
//
//  Tapping a song's name on the lock screen, in Control Center or in the Dynamic Island opens the app iOS has noted as the
//  parent of what plays. An app in Tandem goes by its own name (com.spotify.client), and no app of that name is installed,
//  so nothing opened. Here iOS is told that it is Tandem, in the way WebKit does it for the apps that show a page.
//
//  A web page plays in a process of WebKit's. WebKit asks iOS there for the name of the app that shows the page, by a token.
//  The token given is this process's own, as it is without this, so nothing changes but the name that comes out.
//
//  Nothing is linked: this is loaded before the app, and most apps play nothing.
//
@import Foundation;
#import <dlfcn.h>
#import <mach/mach.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "utils.h"
#include "TDAppState.h"

TDAppState *TDAppStatePage(void);

static NSString *tandem;
static dispatch_queue_t queue;
static dispatch_source_t timer;
/// All of these only on `queue`.
static BOOL hasSong, isWaiting;
static double toldAt;

static void note(uint32_t what) {
    TDAppState *state = TDAppStatePage();
    if(state) state->player |= what;
}

#pragma mark - what the app plays itself

/// Only on `queue`.
static void tell(void) {
    static void *(*origin)(void);
    static void (*setParent)(void *, CFStringRef);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *library = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
        if(!library) return;
        origin = (void *(*)(void))dlsym(library, "MRMediaRemoteGetLocalOrigin");
        setParent = (void (*)(void *, CFStringRef))dlsym(library, "MRMediaRemoteSetParentApplication");
    });
    void *here = origin && setParent ? origin() : NULL;
    if(!here) {
        note(TD_PLAYER_REFUSED);
        return;
    }
    setParent(here, (__bridge CFStringRef)tandem);
    toldAt = NSProcessInfo.processInfo.systemUptime;
    note(TD_PLAYER_TOLD);
}

static void (*oldSetInfo)(id, SEL, NSDictionary *);
static void setInfo(id self, SEL selector, NSDictionary *info) {
    oldSetInfo(self, selector, info);
    BOOL isSong = info != nil;
    dispatch_async(queue, ^{
        hasSong = isSong;
        if(!isSong || isWaiting) return;
        isWaiting = YES;
        // some apps say it many times in a row
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC / 10), queue, ^{
            isWaiting = NO;
            if(hasSong) tell();
        });
    });
}

#pragma mark - what a web page in it plays

typedef id (*ProxyOfToken)(id, SEL, audit_token_t, NSError **);
static ProxyOfToken oldProxy;

/// Only WebKit's question about this process gets another answer.
static id proxyOfToken(id self, SEL selector, audit_token_t token, NSError **error) {
    void *caller = __builtin_extract_return_addr(__builtin_return_address(0));
    Dl_info from;
    if(token.val[5] == (unsigned int)getpid() && dladdr(caller, &from) && from.dli_fname && strstr(from.dli_fname, "/WebKit.framework/")) {
        Class type = NSClassFromString(@"LSApplicationProxy");
        SEL named = NSSelectorFromString(@"applicationProxyForIdentifier:");
        id found = [type respondsToSelector:named] ? ((id (*)(id, SEL, id))objc_msgSend)(type, named, tandem) : nil;
        if(found) {
            if(error) *error = nil;
            note(TD_PLAYER_WEB);
            return found;
        }
    }
    return oldProxy(self, selector, token, error);
}

static id (*oldWebView)(id, SEL, CGRect, id);
static id webView(id self, SEL selector, CGRect frame, id configuration) {
    id made = oldWebView(self, selector, frame, configuration);
    // iOS 18.4
    SEL set = NSSelectorFromString(@"setPresentingApplicationAuditToken:");
    audit_token_t token;
    mach_msg_type_number_t size = TASK_AUDIT_TOKEN_COUNT;
    if([made respondsToSelector:set] && task_info(mach_task_self(), TASK_AUDIT_TOKEN, (task_info_t)&token, &size) == KERN_SUCCESS) {
        ((void (*)(id, SEL, audit_token_t))objc_msgSend)(made, set, token);
    }
    return made;
}

#pragma mark - start

static IMP replace(Method method, IMP with) { return method ? method_setImplementation(method, with) : NULL; }

/// Both may come with a part of the app that is loaded later.
static void lookForPlayers(void) {
    static BOOL hasCenter, hasWeb;
    if(!hasCenter) {
        Method method = class_getInstanceMethod(NSClassFromString(@"MPNowPlayingInfoCenter"), NSSelectorFromString(@"setNowPlayingInfo:"));
        if(method) {
            hasCenter = YES;
            oldSetInfo = (void *)method_getImplementation(method);
            replace(method, (IMP)setInfo);
        }
    }
    if(!hasWeb) {
        Method made = class_getInstanceMethod(NSClassFromString(@"WKWebView"), NSSelectorFromString(@"initWithFrame:configuration:"));
        Method asked = class_getClassMethod(NSClassFromString(@"LSBundleProxy"), NSSelectorFromString(@"bundleProxyWithAuditToken:error:"));
        // without the second one the page would be named after this process, which can't be opened either
        if(made && asked) {
            hasWeb = YES;
            oldProxy = (ProxyOfToken)method_getImplementation(asked);
            replace(asked, (IMP)proxyOfToken);
            oldWebView = (void *)method_getImplementation(made);
            replace(made, (IMP)webView);
        }
    }
}

/// Right before the app's own main, when what it is made of is loaded.
void TDNowPlayingStart(void) {
    // the last thing before the app itself runs
    TDAppState *page = TDAppStatePage();
    if(page) page->loaded = NSDate.date.timeIntervalSince1970;
    NSString *path = NSUserDefaults.lcMainBundle.bundlePath;
    if(NSUserDefaults.isLiveProcess) path = path.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    // as it is installed: the name gets the owner's team at the end
    tandem = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"Info.plist"]][@"CFBundleIdentifier"];
    if(![tandem isKindOfClass:NSString.class] || !tandem.length) return;
    queue = dispatch_queue_create("io.github.seifonyx.tandem.player", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    lookForPlayers();
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), 5 * NSEC_PER_SEC, 2 * NSEC_PER_SEC);
    dispatch_source_set_event_handler(timer, ^{ @autoreleasepool {
        lookForPlayers();
        // again now and then: iOS's player service forgets it when it starts anew
        if(hasSong && NSProcessInfo.processInfo.systemUptime - toldAt > 30) tell();
    } });
    dispatch_resume(timer);
}
