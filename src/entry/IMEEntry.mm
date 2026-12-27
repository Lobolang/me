#import <UIKit/UIKit.h>
#import "../ui/IMEOverlayManager.h"

extern "C" __attribute__((visibility("default"))) void iMemEditorShowOverlay(void) {
    [[IMEOverlayManager sharedManager] showPanel];
}

__attribute__((constructor)) static void IMEAutoInitialize(void) {
    @autoreleasepool {
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
                        [[IMEOverlayManager sharedManager] attachIfNeeded];
                    }];

        [nc addObserverForName:UISceneDidActivateNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
                        [[IMEOverlayManager sharedManager] attachIfNeeded];
                    }];

        // Also handle late dlopen injection after the app is already active.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                           [[IMEOverlayManager sharedManager] attachIfNeeded];
                       });
    }
}
