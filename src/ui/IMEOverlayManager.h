#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface IMEOverlayManager : NSObject

+ (instancetype)sharedManager;
- (void)attachIfNeeded;
- (void)showPanel;
- (void)hidePanel;

@end

NS_ASSUME_NONNULL_END
