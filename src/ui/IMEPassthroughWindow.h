#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Transparent overlay UIWindow that passes all touches outside interactive subviews
/// straight through to the underlying host application.
@interface IMEPassthroughWindow : UIWindow
@end

NS_ASSUME_NONNULL_END
