//
//  TDSuspendGuard.m
//  Tandem
//
//  iOS ends an app with 0xDEAD10CC when it is about to pause it and the app still has a file locked outside its own
//  container. Every app in Tandem keeps its files in Tandem's container, so any open database is enough. A file with
//  the attribute below is left out of that check.
//
//  Dead10ccFix does the same when the extension's host says that it went to the background. Since iOS 18 LiveContainer
//  has the scene say so instead, and that notification never comes. This doesn't depend on being told: every open file
//  is marked within seconds, once, and the mark stays with the file.
//
@import Foundation;
#include <mach/mach.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/xattr.h>
#include <time.h>
#include <unistd.h>
#include "utils.h"
#include "./libproc.h"
#include "./proc_info.h"
#include "TDAppState.h"

static const char *const TDSuspendAttribute = "com.apple.runningboard.can-suspend-locked";
static dispatch_queue_t guardQueue;
static dispatch_source_t guardTimer;
static NSMutableSet<NSNumber *> *markedFiles;
static TDAppState *state;

/// Nil in an app that has none.
TDAppState *TDAppStatePage(void) { return state; }

/// Only on guardQueue.
static void markOpenFiles(void) {
    pid_t pid = getpid();
    int size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if(size <= 0) return;
    struct proc_fdinfo *files = malloc(size);
    if(!files) return;
    size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, files, size);
    int count = size > 0 ? size / (int)sizeof(struct proc_fdinfo) : 0;
    for(int i = 0; i < count; i++) {
        if(files[i].proc_fdtype != PROX_FDTYPE_VNODE) continue;
        struct vnode_fdinfowithpath info;
        if(proc_pidfdinfo(pid, files[i].proc_fd, PROC_PIDFDVNODEPATHINFO, &info, sizeof(info)) < (int)sizeof(info)) continue;
        const char *path = info.pvip.vip_path;
        struct stat found;
        // nothing inside an app itself: only its data is ever locked
        if(!path[0] || strstr(path, ".app/") || stat(path, &found) != 0 || !S_ISREG(found.st_mode)) continue;
        NSNumber *file = @(((uint64_t)found.st_dev << 48) ^ (uint64_t)found.st_ino);
        if([markedFiles containsObject:file]) continue;
        unsigned char value = 0;
        if(getxattr(path, TDSuspendAttribute, &value, 1, 0, 0) != 1 || value == 0) {
            value = 1;
            // refused for files that aren't the app's own: asked again next time, which costs nothing
            if(setxattr(path, TDSuspendAttribute, &value, 1, 0, 0) != 0) continue;
        }
        [markedFiles addObject:file];
    }
    free(files);
    if(state) state->marked = (uint32_t)markedFiles.count;
}

/// When iOS made this process. 0 when it doesn't say.
static double bornAt(void) {
    struct kinfo_proc info;
    size_t size = sizeof(info);
    int what[] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
    if(sysctl(what, 4, &info, &size, NULL, 0) != 0 || size < sizeof(info)) return 0;
    return info.kp_proc.p_starttime.tv_sec + info.kp_proc.p_starttime.tv_usec / 1e6;
}

static uint32_t memoryInMB(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if(task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return 0;
    return (uint32_t)(info.phys_footprint >> 20);
}

static void openState(void) {
    const char *home = getenv("HOME");
    if(!home) return;
    int file = open([@(home) stringByAppendingPathComponent:@TD_APP_STATE_FILE].fileSystemRepresentation, O_RDWR | O_CREAT, 0600);
    if(file < 0) return;
    if(ftruncate(file, sizeof(TDAppState)) == 0) {
        void *page = mmap(NULL, sizeof(TDAppState), PROT_READ | PROT_WRITE, MAP_SHARED, file, 0);
        if(page != MAP_FAILED) {
            state = page;
            *state = (TDAppState){ .magic = TD_APP_STATE_MAGIC, .pid = getpid(), .born = bornAt(), .begun = NSDate.date.timeIntervalSince1970 };
        }
    }
    close(file);
}

/// What the app itself told iOS for the lock screen. Nothing is loaded for it: an app without MediaPlayer plays nothing.
static BOOL isPlaying(void) {
    @try {
        id center = [NSClassFromString(@"MPNowPlayingInfoCenter") valueForKey:@"defaultCenter"];
        NSDictionary *info = [center valueForKey:@"nowPlayingInfo"];
        return [info isKindOfClass:NSDictionary.class] && [info[@"MPNowPlayingInfoPropertyPlaybackRate"] doubleValue] > 0;
    } @catch(NSException *exception) {
        return NO;
    }
}

void TDStatusBarStart(TDAppState *state);

void TDSuspendGuardStart(void) {
    guardQueue = dispatch_queue_create("io.github.seifonyx.tandem.guard", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    markedFiles = [NSMutableSet set];
    openState();
    TDStatusBarStart(state);

    guardTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, guardQueue);
    dispatch_source_set_timer(guardTimer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), 3 * NSEC_PER_SEC, NSEC_PER_SEC);
    dispatch_source_set_event_handler(guardTimer, ^{ @autoreleasepool {
        markOpenFiles();
        if(state) {
            state->alive = NSDate.date.timeIntervalSince1970;
            state->playing = isPlaying();
            state->memory = memoryInMB();
            state->work = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) / 1e9;
        }
    } });
    dispatch_resume(guardTimer);

    // iOS can pause the app a moment after any of these: whatever was opened since the last look is marked first
    for(NSString *name in @[
        NSExtensionHostDidEnterBackgroundNotification, NSExtensionHostWillResignActiveNotification,
        @"UIApplicationDidEnterBackgroundNotification", @"UISceneDidEnterBackgroundNotification",
        @"UIApplicationWillResignActiveNotification", @"UISceneWillDeactivateNotification",
    ]) {
        BOOL isBackground = [name containsString:@"DidEnterBackground"];
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            dispatch_sync(guardQueue, ^{ @autoreleasepool {
                markOpenFiles();
                if(state && isBackground) state->background = NSDate.date.timeIntervalSince1970;
            } });
        }];
    }
}
