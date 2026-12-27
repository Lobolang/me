#import "IMEOverlayManager.h"
#import "IMEPassthroughWindow.h"

#include "../core/ime_engine.h"
#include "../core/ime_mach_backend.h"

#include <memory>
#include <vector>

namespace {

UIColor *IMEColorHex(uint32_t rgb, CGFloat alpha = 1.0) {
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:alpha];
}

UIButton *IMEMakeButton(NSString *title, uint32_t bgHex, id target, SEL action) {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:title forState:UIControlStateNormal];
    [btn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.4] forState:UIControlStateDisabled];
    btn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    btn.backgroundColor = IMEColorHex(bgHex);
    btn.layer.cornerRadius = 8;
    [btn addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

}  // namespace

@interface IMEOverlayViewController : UIViewController <UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate>

@property (nonatomic, assign) ime::MemoryEngine *engine;

// Floating ball
@property (nonatomic, strong) UIButton *floatingBall;
@property (nonatomic, strong) UIView *freezeIndicatorDot;

// Panel container
@property (nonatomic, strong) UIView *panelView;
@property (nonatomic, strong) UILabel *titleCountLabel;
@property (nonatomic, strong) UISegmentedControl *tabControl;

// Tab 0: Search + Results
@property (nonatomic, strong) UIView *searchTabView;
@property (nonatomic, strong) UITextField *valueField;
@property (nonatomic, strong) UISegmentedControl *typeControl;
@property (nonatomic, strong) UIButton *firstScanBtn;
@property (nonatomic, strong) UIButton *refineBtn;
@property (nonatomic, strong) UIButton *resetBtn;
@property (nonatomic, strong) UISwitch *heapOnlySwitch;
@property (nonatomic, strong) UIButton *modifyAllBtn;
@property (nonatomic, strong) UIButton *refreshBtn;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIProgressView *progressBar;
@property (nonatomic, strong) UITableView *resultsTable;

// Tab 1: Freeze list
@property (nonatomic, strong) UIView *freezeTabView;
@property (nonatomic, strong) UISegmentedControl *intervalControl;
@property (nonatomic, strong) UITableView *freezeTable;

// Tab 2: Process / Safety Info
@property (nonatomic, strong) UIView *infoTabView;
@property (nonatomic, strong) UITextView *infoTextView;

@property (nonatomic, strong) dispatch_queue_t scanQueue;
@property (nonatomic, assign) BOOL panelVisible;
@property (nonatomic, copy, nullable) void (^onPanelVisibilityChanged)(BOOL visible);

- (void)setPanelShown:(BOOL)shown animated:(BOOL)animated;

@end

@implementation IMEOverlayViewController {
    std::vector<ime::LiveMatchView> _visibleMatches;
    std::vector<ime::FreezeEntry> _freezeEntries;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    self.scanQueue = dispatch_queue_create("com.imemeditor.scan", DISPATCH_QUEUE_SERIAL);

    [self setupFloatingBall];
    [self setupPanelView];
    [self setPanelShown:NO animated:NO];
    [self refreshInfoText];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (CGRectEqualToRect(self.floatingBall.frame, CGRectZero)) {
        CGFloat topInset = self.view.safeAreaInsets.top;
        CGFloat ballSize = 50.0;
        self.floatingBall.frame = CGRectMake(
            self.view.bounds.size.width - ballSize - 12.0,
            MAX(topInset + 72.0, 120.0),
            ballSize,
            ballSize);
    }
    if (CGRectEqualToRect(self.panelView.frame, CGRectZero)) {
        CGFloat w = MIN(self.view.bounds.size.width - 24.0, 386.0);
        CGFloat h = MIN(self.view.bounds.size.height * 0.66, 540.0);
        self.panelView.frame = CGRectMake(
            (self.view.bounds.size.width - w) * 0.5,
            (self.view.bounds.size.height - h) * 0.5,
            w,
            h);
    }
}

#pragma mark - Floating Ball

- (void)setupFloatingBall {
    UIButton *ball = [UIButton buttonWithType:UIButtonTypeCustom];
    ball.backgroundColor = IMEColorHex(0x111726, 0.92);
    ball.layer.cornerRadius = 25.0;
    ball.layer.borderWidth = 1.8;
    ball.layer.borderColor = IMEColorHex(0x00D4AA).CGColor;
    ball.layer.shadowColor = UIColor.blackColor.CGColor;
    ball.layer.shadowOpacity = 0.45;
    ball.layer.shadowRadius = 8.0;
    ball.layer.shadowOffset = CGSizeMake(0, 3);
    [ball setTitle:@"ME" forState:UIControlStateNormal];
    [ball setTitleColor:IMEColorHex(0x00F5C4) forState:UIControlStateNormal];
    ball.titleLabel.font = [UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightBold];
    [ball addTarget:self action:@selector(onBallTapped) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onBallPanned:)];
    [ball addGestureRecognizer:pan];

    UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(36, 4, 10, 10)];
    dot.backgroundColor = IMEColorHex(0xF59E0B);
    dot.layer.cornerRadius = 5.0;
    dot.hidden = YES;
    [ball addSubview:dot];

    self.freezeIndicatorDot = dot;
    self.floatingBall = ball;
    [self.view addSubview:ball];
    [self scheduleBallFade];
}

- (void)scheduleBallFade {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeBallToIdle) object:nil];
    self.floatingBall.alpha = 1.0;
    [self performSelector:@selector(fadeBallToIdle) withObject:nil afterDelay:2.5];
}

- (void)fadeBallToIdle {
    if (!self.panelVisible) {
        [UIView animateWithDuration:0.3 animations:^{
            self.floatingBall.alpha = 0.58;
        }];
    }
}

- (void)onBallTapped {
    [self setPanelShown:!self.panelVisible animated:YES];
}

- (void)onBallPanned:(UIPanGestureRecognizer *)gr {
    [self scheduleBallFade];
    CGPoint delta = [gr translationInView:self.view];
    [gr setTranslation:CGPointZero inView:self.view];

    CGPoint center = self.floatingBall.center;
    center.x += delta.x;
    center.y += delta.y;

    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat half = self.floatingBall.bounds.size.width * 0.5;
    center.x = MAX(half + 6.0, MIN(self.view.bounds.size.width - half - 6.0, center.x));
    center.y = MAX(safe.top + half + 6.0, MIN(self.view.bounds.size.height - safe.bottom - half - 6.0, center.y));
    self.floatingBall.center = center;

    if (gr.state == UIGestureRecognizerStateEnded || gr.state == UIGestureRecognizerStateCancelled) {
        CGFloat snapX = (center.x < self.view.bounds.size.width * 0.5)
                            ? (half + 8.0)
                            : (self.view.bounds.size.width - half - 8.0);
        [UIView animateWithDuration:0.22
                              delay:0
             usingSpringWithDamping:0.82
              initialSpringVelocity:0.4
                            options:UIViewAnimationOptionCurveEaseOut
                         animations:^{
                             self.floatingBall.center = CGPointMake(snapX, center.y);
                         }
                         completion:nil];
    }
}

#pragma mark - Main Panel

- (void)setupPanelView {
    UIView *panel = [[UIView alloc] initWithFrame:CGRectZero];
    panel.backgroundColor = IMEColorHex(0x101522, 0.96);
    panel.layer.cornerRadius = 16.0;
    panel.layer.borderWidth = 1.0;
    panel.layer.borderColor = IMEColorHex(0x28334A).CGColor;
    panel.layer.shadowColor = UIColor.blackColor.CGColor;
    panel.layer.shadowOpacity = 0.55;
    panel.layer.shadowRadius = 16.0;
    panel.layer.shadowOffset = CGSizeMake(0, 8);
    panel.clipsToBounds = YES;
    self.panelView = panel;
    [self.view addSubview:panel];

    // Header bar (draggable)
    UIView *header = [[UIView alloc] init];
    header.backgroundColor = IMEColorHex(0x171F33);
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [panel addSubview:header];

    UIPanGestureRecognizer *panelPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPanelPanned:)];
    [header addGestureRecognizer:panelPan];

    UILabel *titleLbl = [[UILabel alloc] init];
    titleLbl.text = @"iMemEditor";
    titleLbl.textColor = IMEColorHex(0x00F5C4);
    titleLbl.font = [UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightBold];
    titleLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:titleLbl];

    UILabel *countLbl = [[UILabel alloc] init];
    countLbl.text = @"就绪";
    countLbl.textColor = IMEColorHex(0x94A3B8);
    countLbl.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    countLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:countLbl];
    self.titleCountLabel = countLbl;

    UIButton *hideBtn = IMEMakeButton(@"收起", 0x28334A, self, @selector(onHideTapped));
    hideBtn.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    hideBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:hideBtn];

    // Tab bar
    UISegmentedControl *tabs = [[UISegmentedControl alloc] initWithItems:@[@"搜索", @"锁定", @"状态"]];
    tabs.selectedSegmentIndex = 0;
    tabs.backgroundColor = IMEColorHex(0x192236);
    tabs.selectedSegmentTintColor = IMEColorHex(0x00A884);
    [tabs setTitleTextAttributes:@{NSForegroundColorAttributeName: IMEColorHex(0xCBD5E1), NSFontAttributeName: [UIFont systemFontOfSize:12 weight:UIFontWeightMedium]} forState:UIControlStateNormal];
    [tabs setTitleTextAttributes:@{NSForegroundColorAttributeName: UIColor.whiteColor, NSFontAttributeName: [UIFont systemFontOfSize:12 weight:UIFontWeightBold]} forState:UIControlStateSelected];
    [tabs addTarget:self action:@selector(onTabChanged:) forControlEvents:UIControlEventValueChanged];
    tabs.translatesAutoresizingMaskIntoConstraints = NO;
    [panel addSubview:tabs];
    self.tabControl = tabs;

    // Tab container views
    self.searchTabView = [self buildSearchTab];
    self.freezeTabView = [self buildFreezeTab];
    self.infoTabView = [self buildInfoTab];

    for (UIView *v in @[self.searchTabView, self.freezeTabView, self.infoTabView]) {
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [panel addSubview:v];
        [NSLayoutConstraint activateConstraints:@[
            [v.topAnchor constraintEqualToAnchor:tabs.bottomAnchor constant:8],
            [v.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:10],
            [v.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-10],
            [v.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-10],
        ]];
    }

    self.freezeTabView.hidden = YES;
    self.infoTabView.hidden = YES;

    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor constraintEqualToAnchor:panel.topAnchor],
        [header.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [header.heightAnchor constraintEqualToConstant:44],

        [titleLbl.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:12],
        [titleLbl.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],

        [countLbl.leadingAnchor constraintEqualToAnchor:titleLbl.trailingAnchor constant:8],
        [countLbl.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],

        [hideBtn.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-10],
        [hideBtn.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [hideBtn.widthAnchor constraintEqualToConstant:52],
        [hideBtn.heightAnchor constraintEqualToConstant:28],

        [tabs.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:8],
        [tabs.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:10],
        [tabs.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-10],
        [tabs.heightAnchor constraintEqualToConstant:30],
    ]];
}

- (UIView *)buildSearchTab {
    UIView *container = [[UIView alloc] init];

    UITextField *tf = [[UITextField alloc] init];
    tf.placeholder = @"输入数值（支持范围 如 100~200 或 0x64）";
    tf.textColor = UIColor.whiteColor;
    tf.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightMedium];
    tf.backgroundColor = IMEColorHex(0x1A2338);
    tf.layer.cornerRadius = 8;
    tf.layer.borderWidth = 1;
    tf.layer.borderColor = IMEColorHex(0x2F3D5C).CGColor;
    tf.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
    tf.leftViewMode = UITextFieldViewModeAlways;
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    tf.returnKeyType = UIReturnKeySearch;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.attributedPlaceholder = [[NSAttributedString alloc] initWithString:tf.placeholder attributes:@{NSForegroundColorAttributeName: IMEColorHex(0x64748B)}];
    tf.delegate = self;
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:tf];
    self.valueField = tf;

    UISegmentedControl *typeCtrl = [[UISegmentedControl alloc] initWithItems:@[@"I32", @"I64", @"F32", @"F64"]];
    typeCtrl.selectedSegmentIndex = 0;
    typeCtrl.backgroundColor = IMEColorHex(0x1A2338);
    typeCtrl.selectedSegmentTintColor = IMEColorHex(0x3B82F6);
    [typeCtrl setTitleTextAttributes:@{NSForegroundColorAttributeName: IMEColorHex(0xCBD5E1), NSFontAttributeName: [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightSemibold]} forState:UIControlStateNormal];
    [typeCtrl setTitleTextAttributes:@{NSForegroundColorAttributeName: UIColor.whiteColor, NSFontAttributeName: [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightBold]} forState:UIControlStateSelected];
    typeCtrl.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:typeCtrl];
    self.typeControl = typeCtrl;

    UIButton *newBtn = IMEMakeButton(@"首次搜索", 0x059669, self, @selector(onNewScanTapped));
    UIButton *refineBtn = IMEMakeButton(@"二次筛选", 0x2563EB, self, @selector(onRefineScanTapped));
    UIButton *resetBtn = IMEMakeButton(@"重置", 0x475569, self, @selector(onResetScanTapped));
    refineBtn.enabled = NO;
    self.firstScanBtn = newBtn;
    self.refineBtn = refineBtn;
    self.resetBtn = resetBtn;

    UIStackView *btnRow = [[UIStackView alloc] initWithArrangedSubviews:@[newBtn, refineBtn, resetBtn]];
    btnRow.axis = UILayoutConstraintAxisHorizontal;
    btnRow.spacing = 6;
    btnRow.distribution = UIStackViewDistributionFillProportionally;
    btnRow.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:btnRow];

    // Options & quick action row
    UILabel *heapLbl = [[UILabel alloc] init];
    heapLbl.text = @"仅堆区";
    heapLbl.textColor = IMEColorHex(0x94A3B8);
    heapLbl.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    heapLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:heapLbl];

    UISwitch *heapSw = [[UISwitch alloc] init];
    heapSw.on = NO;
    heapSw.transform = CGAffineTransformMakeScale(0.7, 0.7);
    heapSw.onTintColor = IMEColorHex(0x00A884);
    heapSw.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:heapSw];
    self.heapOnlySwitch = heapSw;

    UIButton *modAllBtn = IMEMakeButton(@"全部修改", 0xD97706, self, @selector(onModifyAllTapped));
    modAllBtn.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    modAllBtn.enabled = NO;
    modAllBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:modAllBtn];
    self.modifyAllBtn = modAllBtn;

    UIButton *refreshBtn = IMEMakeButton(@"刷新", 0x334155, self, @selector(onRefreshResultsTapped));
    refreshBtn.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    refreshBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:refreshBtn];
    self.refreshBtn = refreshBtn;

    UILabel *statusLbl = [[UILabel alloc] init];
    statusLbl.text = @"输入数值并点击「首次搜索」开始定位";
    statusLbl.textColor = IMEColorHex(0x94A3B8);
    statusLbl.font = [UIFont systemFontOfSize:11];
    statusLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:statusLbl];
    self.statusLabel = statusLbl;

    UIProgressView *prog = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    prog.progressTintColor = IMEColorHex(0x00D4AA);
    prog.trackTintColor = IMEColorHex(0x1E293B);
    prog.progress = 0;
    prog.hidden = YES;
    prog.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:prog];
    self.progressBar = prog;

    UITableView *table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    table.backgroundColor = IMEColorHex(0x0B101B);
    table.layer.cornerRadius = 8;
    table.layer.borderWidth = 1;
    table.layer.borderColor = IMEColorHex(0x1E293B).CGColor;
    table.separatorColor = IMEColorHex(0x1E293B);
    table.rowHeight = 46;
    table.dataSource = self;
    table.delegate = self;
    table.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:table];
    self.resultsTable = table;

    [NSLayoutConstraint activateConstraints:@[
        [tf.topAnchor constraintEqualToAnchor:container.topAnchor],
        [tf.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [tf.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [tf.heightAnchor constraintEqualToConstant:36],

        [typeCtrl.topAnchor constraintEqualToAnchor:tf.bottomAnchor constant:6],
        [typeCtrl.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [typeCtrl.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [typeCtrl.heightAnchor constraintEqualToConstant:28],

        [btnRow.topAnchor constraintEqualToAnchor:typeCtrl.bottomAnchor constant:6],
        [btnRow.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [btnRow.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [btnRow.heightAnchor constraintEqualToConstant:34],

        [heapLbl.topAnchor constraintEqualToAnchor:btnRow.bottomAnchor constant:10],
        [heapLbl.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:2],

        [heapSw.centerYAnchor constraintEqualToAnchor:heapLbl.centerYAnchor],
        [heapSw.leadingAnchor constraintEqualToAnchor:heapLbl.trailingAnchor constant:2],

        [refreshBtn.centerYAnchor constraintEqualToAnchor:heapLbl.centerYAnchor],
        [refreshBtn.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [refreshBtn.widthAnchor constraintEqualToConstant:48],
        [refreshBtn.heightAnchor constraintEqualToConstant:24],

        [modAllBtn.centerYAnchor constraintEqualToAnchor:heapLbl.centerYAnchor],
        [modAllBtn.trailingAnchor constraintEqualToAnchor:refreshBtn.leadingAnchor constant:-6],
        [modAllBtn.widthAnchor constraintEqualToConstant:68],
        [modAllBtn.heightAnchor constraintEqualToConstant:24],

        [statusLbl.topAnchor constraintEqualToAnchor:heapLbl.bottomAnchor constant:8],
        [statusLbl.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:2],
        [statusLbl.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-2],

        [prog.topAnchor constraintEqualToAnchor:statusLbl.bottomAnchor constant:4],
        [prog.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [prog.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],

        [table.topAnchor constraintEqualToAnchor:prog.bottomAnchor constant:6],
        [table.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [table.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [table.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
    ]];

    return container;
}

- (UIView *)buildFreezeTab {
    UIView *container = [[UIView alloc] init];

    UILabel *lbl = [[UILabel alloc] init];
    lbl.text = @"写入周期";
    lbl.textColor = IMEColorHex(0x94A3B8);
    lbl.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:lbl];

    UISegmentedControl *intCtrl = [[UISegmentedControl alloc] initWithItems:@[@"30ms", @"50ms", @"150ms"]];
    intCtrl.selectedSegmentIndex = 1;
    intCtrl.backgroundColor = IMEColorHex(0x1A2338);
    intCtrl.selectedSegmentTintColor = IMEColorHex(0xF59E0B);
    [intCtrl setTitleTextAttributes:@{NSForegroundColorAttributeName: IMEColorHex(0xCBD5E1), NSFontAttributeName: [UIFont systemFontOfSize:11]} forState:UIControlStateNormal];
    [intCtrl setTitleTextAttributes:@{NSForegroundColorAttributeName: UIColor.blackColor, NSFontAttributeName: [UIFont systemFontOfSize:11 weight:UIFontWeightBold]} forState:UIControlStateSelected];
    [intCtrl addTarget:self action:@selector(onFreezeIntervalChanged:) forControlEvents:UIControlEventValueChanged];
    intCtrl.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:intCtrl];
    self.intervalControl = intCtrl;

    UIButton *clearBtn = IMEMakeButton(@"清空", 0xDC2626, self, @selector(onClearFreezesTapped));
    clearBtn.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    clearBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:clearBtn];

    UITableView *table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    table.backgroundColor = IMEColorHex(0x0B101B);
    table.layer.cornerRadius = 8;
    table.layer.borderWidth = 1;
    table.layer.borderColor = IMEColorHex(0x1E293B).CGColor;
    table.separatorColor = IMEColorHex(0x1E293B);
    table.rowHeight = 50;
    table.dataSource = self;
    table.delegate = self;
    table.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:table];
    self.freezeTable = table;

    [NSLayoutConstraint activateConstraints:@[
        [lbl.topAnchor constraintEqualToAnchor:container.topAnchor constant:6],
        [lbl.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],

        [intCtrl.centerYAnchor constraintEqualToAnchor:lbl.centerYAnchor],
        [intCtrl.leadingAnchor constraintEqualToAnchor:lbl.trailingAnchor constant:8],
        [intCtrl.heightAnchor constraintEqualToConstant:26],

        [clearBtn.centerYAnchor constraintEqualToAnchor:lbl.centerYAnchor],
        [clearBtn.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [clearBtn.widthAnchor constraintEqualToConstant:48],
        [clearBtn.heightAnchor constraintEqualToConstant:26],

        [table.topAnchor constraintEqualToAnchor:intCtrl.bottomAnchor constant:10],
        [table.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [table.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [table.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
    ]];

    return container;
}

- (UIView *)buildInfoTab {
    UIView *container = [[UIView alloc] init];

    UITextView *tv = [[UITextView alloc] init];
    tv.editable = NO;
    tv.backgroundColor = IMEColorHex(0x0B101B);
    tv.textColor = IMEColorHex(0xCBD5E1);
    tv.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    tv.layer.cornerRadius = 8;
    tv.layer.borderWidth = 1;
    tv.layer.borderColor = IMEColorHex(0x1E293B).CGColor;
    tv.textContainerInset = UIEdgeInsetsMake(10, 10, 10, 10);
    tv.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:tv];
    self.infoTextView = tv;

    [NSLayoutConstraint activateConstraints:@[
        [tv.topAnchor constraintEqualToAnchor:container.topAnchor],
        [tv.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [tv.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [tv.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
    ]];

    return container;
}

#pragma mark - Panel Visibility & Dragging

- (void)setPanelShown:(BOOL)shown animated:(BOOL)animated {
    self.panelVisible = shown;
    if (self.onPanelVisibilityChanged) {
        self.onPanelVisibilityChanged(shown);
    }
    if (!shown) {
        [self.view endEditing:YES];
    } else {
        [self reloadMatchesAndFreezes];
        [self refreshInfoText];
    }

    void (^changes)(void) = ^{
        self.panelView.alpha = shown ? 1.0 : 0.0;
        self.panelView.transform = shown ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.92, 0.92);
        self.floatingBall.alpha = shown ? 0.25 : 1.0;
    };

    if (shown) {
        self.panelView.hidden = NO;
    }

    if (animated) {
        [UIView animateWithDuration:0.2 animations:changes completion:^(__unused BOOL finished) {
            if (!shown) {
                self.panelView.hidden = YES;
                [self scheduleBallFade];
            }
        }];
    } else {
        changes();
        self.panelView.hidden = !shown;
    }
}

- (void)onHideTapped {
    [self setPanelShown:NO animated:YES];
}

- (void)onPanelPanned:(UIPanGestureRecognizer *)gr {
    CGPoint delta = [gr translationInView:self.view];
    [gr setTranslation:CGPointZero inView:self.view];

    CGPoint center = self.panelView.center;
    center.x += delta.x;
    center.y += delta.y;

    CGFloat halfW = self.panelView.bounds.size.width * 0.5;
    CGFloat halfH = self.panelView.bounds.size.height * 0.5;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    center.x = MAX(halfW - 40, MIN(self.view.bounds.size.width - halfW + 40, center.x));
    center.y = MAX(safe.top + halfH, MIN(self.view.bounds.size.height - safe.bottom - 40, center.y));
    self.panelView.center = center;
}

- (void)onTabChanged:(UISegmentedControl *)sender {
    [self.view endEditing:YES];
    self.searchTabView.hidden = (sender.selectedSegmentIndex != 0);
    self.freezeTabView.hidden = (sender.selectedSegmentIndex != 1);
    self.infoTabView.hidden = (sender.selectedSegmentIndex != 2);
    if (sender.selectedSegmentIndex == 0 || sender.selectedSegmentIndex == 1) {
        [self reloadMatchesAndFreezes];
    } else {
        [self refreshInfoText];
    }
}

#pragma mark - Scan Actions

- (ime::ValueType)selectedValueType {
    switch (self.typeControl.selectedSegmentIndex) {
        case 1: return ime::ValueType::Int64;
        case 2: return ime::ValueType::Float32;
        case 3: return ime::ValueType::Float64;
        default: return ime::ValueType::Int32;
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    if (self.engine && self.engine->HasActiveScan() && self.engine->MatchCount() > 0) {
        [self onRefineScanTapped];
    } else {
        [self onNewScanTapped];
    }
    return YES;
}

- (void)onNewScanTapped {
    [self executeScanIsRefine:NO];
}

- (void)onRefineScanTapped {
    [self executeScanIsRefine:YES];
}

- (void)executeScanIsRefine:(BOOL)isRefine {
    [self.view endEditing:YES];
    if (!self.engine || self.engine->IsScanning()) return;

    NSString *rawText = self.valueField.text ?: @"";
    ime::ValueType type = isRefine ? self.engine->ActiveValueType() : [self selectedValueType];
    ime::ScanValue query;
    std::string err;
    if (!ime::ParseScanValue(rawText.UTF8String, type, query, err)) {
        self.statusLabel.text = [NSString stringWithUTF8String:err.c_str()];
        self.statusLabel.textColor = IMEColorHex(0xF87171);
        return;
    }

    ime::ScanOptions opts;
    opts.heapOnly = self.heapOnlySwitch.isOn;
    opts.aligned = true;

    self.firstScanBtn.enabled = NO;
    self.refineBtn.enabled = NO;
    self.progressBar.hidden = NO;
    self.progressBar.progress = 0.02f;
    self.statusLabel.textColor = IMEColorHex(0x38BDF8);
    self.statusLabel.text = isRefine ? @"正在二次筛选..." : @"正在全量扫描可写内存...";

    __weak __typeof__(self) weakSelf = self;
    dispatch_async(self.scanQueue, ^{
        auto progressCb = [weakSelf](float pct, size_t count) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong __typeof__(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) return;
                strongSelf.progressBar.progress = pct;
                strongSelf.statusLabel.text = [NSString stringWithFormat:@"扫描中 %.0f%% · 暂命中 %zu 条", pct * 100.0f, count];
            });
        };

        ime::ScanStats stats = isRefine
                                   ? self.engine->RefineScan(query, progressCb)
                                   : self.engine->NewScan(query, opts, progressCb);

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong __typeof__(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf.firstScanBtn.enabled = YES;
            strongSelf.progressBar.hidden = YES;

            double scannedMB = static_cast<double>(stats.bytesScanned) / (1024.0 * 1024.0);
            NSString *truncNote = stats.truncated ? @" (已达上限)" : @"";
            strongSelf.statusLabel.textColor = stats.matchCount > 0 ? IMEColorHex(0x34D399) : IMEColorHex(0xFBBF24);
            strongSelf.statusLabel.text = [NSString stringWithFormat:@"命中 %zu 条%@ · %.1fms · %.1f MB",
                                                                     stats.matchCount, truncNote, stats.durationMs, scannedMB];
            [strongSelf reloadMatchesAndFreezes];
        });
    });
}

- (void)onResetScanTapped {
    [self.view endEditing:YES];
    if (!self.engine) return;
    self.engine->ResetScan();
    self.statusLabel.textColor = IMEColorHex(0x94A3B8);
    self.statusLabel.text = @"已重置搜索结果";
    [self reloadMatchesAndFreezes];
}

- (void)onRefreshResultsTapped {
    [self reloadMatchesAndFreezes];
}

- (void)onModifyAllTapped {
    if (!self.engine) return;
    size_t count = self.engine->MatchCount();
    if (count == 0) return;

    NSString *msg = [NSString stringWithFormat:@"将同时修改前 %zu 条匹配地址（安全上限 500 条）", MIN(count, (size_t)500)];
    [self promptForValueWithTitle:@"批量修改"
                          message:msg
                     defaultValue:self.valueField.text ?: @""
                       completion:^(NSString *input) {
                           ime::ScanValue newVal;
                           std::string err;
                           if (!ime::ParseScanValue(input.UTF8String, self.engine->ActiveValueType(), newVal, err) || newVal.isRange) {
                               self.statusLabel.text = @"请输入单个合法目标数值";
                               self.statusLabel.textColor = IMEColorHex(0xF87171);
                               return;
                           }
                           size_t ok = self.engine->ModifyAllMatches(newVal, 500);
                           self.statusLabel.text = [NSString stringWithFormat:@"批量修改完成：%zu 条成功", ok];
                           self.statusLabel.textColor = IMEColorHex(0x34D399);
                           [self reloadMatchesAndFreezes];
                       }];
}

- (void)onFreezeIntervalChanged:(UISegmentedControl *)sender {
    if (!self.engine) return;
    uint32_t ms = 50;
    if (sender.selectedSegmentIndex == 0) ms = 30;
    else if (sender.selectedSegmentIndex == 2) ms = 150;
    self.engine->SetFreezeIntervalMs(ms);
}

- (void)onClearFreezesTapped {
    if (!self.engine) return;
    self.engine->ClearFreezes();
    [self reloadMatchesAndFreezes];
}

- (void)reloadMatchesAndFreezes {
    if (!self.engine) return;
    size_t totalMatches = self.engine->MatchCount();
    _visibleMatches = self.engine->GetMatchesPage(0, 120);
    _freezeEntries = self.engine->GetFreezes();

    self.refineBtn.enabled = (self.engine->HasActiveScan() && totalMatches > 0);
    self.modifyAllBtn.enabled = (totalMatches > 0 && totalMatches <= 500);
    self.titleCountLabel.text = totalMatches > 0
                                    ? [NSString stringWithFormat:@"%zu 条 · 锁 %zu", totalMatches, _freezeEntries.size()]
                                    : [NSString stringWithFormat:@"就绪 · 锁 %zu", _freezeEntries.size()];

    BOOL anyFreezeActive = NO;
    for (const auto &e : _freezeEntries) {
        if (e.enabled) {
            anyFreezeActive = YES;
            break;
        }
    }
    self.freezeIndicatorDot.hidden = !anyFreezeActive;

    [self.resultsTable reloadData];
    [self.freezeTable reloadData];
}

- (void)refreshInfoText {
    if (!self.engine) return;
    ime::ProcessInfo info = self.engine->GetProcessInfo();
    UIDevice *dev = UIDevice.currentDevice;
    NSString *text = [NSString stringWithFormat:
                                   @"=== 宿主进程信息 ===\n"
                                   @"PID          : %d\n"
                                   @"主二进制      : %s\n"
                                   @"Image Base   : 0x%llX\n"
                                   @"ASLR Slide   : 0x%llX\n"
                                   @"自保护隔离区  : %zu 段（引擎自身内存永不被误扫/误改）\n\n"
                                   @"=== 设备信息 ===\n"
                                   @"系统版本      : %@ %@\n"
                                   @"设备型号      : %@\n\n"
                                   @"=== 快速使用流程（类 KK 修改器） ===\n"
                                   @"1. 选择数值类型（金币通常 I32，血量常为 F32）\n"
                                   @"2. 输入当前数值，点击「首次搜索」\n"
                                   @"3. 返回 App 让数值发生变化\n"
                                   @"4. 输入变化后的新数值，点击「二次筛选」\n"
                                   @"5. 剩余 1~5 条时，点击「改」直接修改，或点「锁」锁定数值\n"
                                   @"提示：支持范围搜索，如输入 95~105",
                                   info.pid,
                                   info.mainImageName.c_str(),
                                   static_cast<unsigned long long>(info.mainImageBase),
                                   static_cast<unsigned long long>(info.mainImageSlide),
                                   info.excludedRangeCount,
                                   dev.systemName,
                                   dev.systemVersion,
                                   dev.model];
    self.infoTextView.text = text;
}

#pragma mark - Alert Prompt Helper

- (void)promptForValueWithTitle:(NSString *)title
                        message:(NSString *)message
                   defaultValue:(NSString *)defaultValue
                     completion:(void (^)(NSString *input))completion {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = defaultValue;
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"确定"
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
                                                NSString *text = alert.textFields.firstObject.text ?: @"";
                                                if (completion) completion(text);
                                            }]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - UITableViewDataSource & Delegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(__unused NSInteger)section {
    if (tableView == self.resultsTable) {
        return static_cast<NSInteger>(_visibleMatches.size());
    }
    return static_cast<NSInteger>(_freezeEntries.size());
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView == self.resultsTable) {
        static NSString *kResId = @"IMEResultCell";
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kResId];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:kResId];
            cell.backgroundColor = IMEColorHex(0x0B101B);
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightBold];
            cell.textLabel.textColor = IMEColorHex(0xF8FAFC);
            cell.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
            cell.detailTextLabel.textColor = IMEColorHex(0x64748B);

            UIButton *editBtn = IMEMakeButton(@"改", 0x2563EB, self, @selector(onCellEditTapped:));
            editBtn.tag = 100;
            editBtn.frame = CGRectMake(0, 0, 38, 28);

            UIButton *lockBtn = IMEMakeButton(@"锁", 0x475569, self, @selector(onCellLockTapped:));
            lockBtn.tag = 101;
            lockBtn.frame = CGRectMake(44, 0, 38, 28);

            UIView *acc = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 82, 28)];
            [acc addSubview:editBtn];
            [acc addSubview:lockBtn];
            cell.accessoryView = acc;
        }

        const auto &m = _visibleMatches[static_cast<size_t>(indexPath.row)];
        std::string valStr = m.readable ? ime::FormatBytes(m.currentBytes, m.type) : "<不可读>";
        cell.textLabel.text = [NSString stringWithFormat:@"%s   [%s]", valStr.c_str(), ime::ValueTypeName(m.type)];
        cell.detailTextLabel.text = [NSString stringWithUTF8String:ime::FormatAddress(m.address).c_str()];

        UIButton *editBtn = (UIButton *)[cell.accessoryView viewWithTag:100];
        UIButton *lockBtn = (UIButton *)[cell.accessoryView viewWithTag:101];
        editBtn.accessibilityIdentifier = [NSString stringWithFormat:@"%ld", (long)indexPath.row];
        lockBtn.accessibilityIdentifier = [NSString stringWithFormat:@"%ld", (long)indexPath.row];
        lockBtn.backgroundColor = m.frozen ? IMEColorHex(0xF59E0B) : IMEColorHex(0x334155);
        [lockBtn setTitle:(m.frozen ? @"已锁" : @"锁") forState:UIControlStateNormal];
        return cell;
    }

    // Freeze table cell
    static NSString *kFrzId = @"IMEFreezeCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kFrzId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:kFrzId];
        cell.backgroundColor = IMEColorHex(0x0B101B);
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightBold];
        cell.textLabel.textColor = IMEColorHex(0xFBBF24);
        cell.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = IMEColorHex(0x94A3B8);

        UISwitch *sw = [[UISwitch alloc] init];
        sw.tag = 200;
        sw.transform = CGAffineTransformMakeScale(0.75, 0.75);
        sw.onTintColor = IMEColorHex(0xF59E0B);
        [sw addTarget:self action:@selector(onFreezeSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        sw.frame = CGRectMake(0, 4, 44, 28);

        UIButton *delBtn = IMEMakeButton(@"删", 0xDC2626, self, @selector(onFreezeDeleteTapped:));
        delBtn.tag = 201;
        delBtn.frame = CGRectMake(48, 4, 34, 28);

        UIView *acc = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 84, 36)];
        [acc addSubview:sw];
        [acc addSubview:delBtn];
        cell.accessoryView = acc;
    }

    const auto &f = _freezeEntries[static_cast<size_t>(indexPath.row)];
    std::string valStr = ime::FormatBytes(f.targetBytes, f.type);
    cell.textLabel.text = [NSString stringWithFormat:@"%s   [%s]", valStr.c_str(), ime::ValueTypeName(f.type)];
    cell.detailTextLabel.text = [NSString stringWithUTF8String:ime::FormatAddress(f.address).c_str()];

    UISwitch *sw = (UISwitch *)[cell.accessoryView viewWithTag:200];
    UIButton *delBtn = (UIButton *)[cell.accessoryView viewWithTag:201];
    sw.on = f.enabled;
    sw.accessibilityIdentifier = [NSString stringWithFormat:@"%llu", static_cast<unsigned long long>(f.id)];
    delBtn.accessibilityIdentifier = sw.accessibilityIdentifier;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView == self.resultsTable) {
        [self editMatchAtIndex:static_cast<size_t>(indexPath.row)];
    } else if (tableView == self.freezeTable) {
        size_t idx = static_cast<size_t>(indexPath.row);
        if (idx >= _freezeEntries.size()) return;
        const auto entry = _freezeEntries[idx];
        NSString *curVal = [NSString stringWithUTF8String:ime::FormatBytes(entry.targetBytes, entry.type).c_str()];
        [self promptForValueWithTitle:@"修改锁定值"
                              message:[NSString stringWithUTF8String:ime::FormatAddress(entry.address).c_str()]
                         defaultValue:curVal
                           completion:^(NSString *input) {
                               ime::ScanValue val;
                               std::string err;
                               if (ime::ParseScanValue(input.UTF8String, entry.type, val, err) && !val.isRange) {
                                   self.engine->UpdateFreezeValue(entry.id, val);
                                   [self reloadMatchesAndFreezes];
                               }
                           }];
    }
}

- (void)onCellEditTapped:(UIButton *)sender {
    NSInteger row = sender.accessibilityIdentifier.integerValue;
    [self editMatchAtIndex:static_cast<size_t>(row)];
}

- (void)editMatchAtIndex:(size_t)idx {
    if (!self.engine || idx >= _visibleMatches.size()) return;
    const auto m = _visibleMatches[idx];
    NSString *curVal = m.readable ? [NSString stringWithUTF8String:ime::FormatBytes(m.currentBytes, m.type).c_str()] : @"";
    [self promptForValueWithTitle:@"修改内存值"
                          message:[NSString stringWithFormat:@"%s (%s)",
                                                             ime::FormatAddress(m.address).c_str(),
                                                             ime::ValueTypeName(m.type)]
                     defaultValue:curVal
                       completion:^(NSString *input) {
                           ime::ScanValue newVal;
                           std::string err;
                           if (!ime::ParseScanValue(input.UTF8String, m.type, newVal, err) || newVal.isRange) {
                               self.statusLabel.text = @"目标数值无效";
                               self.statusLabel.textColor = IMEColorHex(0xF87171);
                               return;
                           }
                           BOOL ok = self.engine->ModifyAddress(m.address, newVal);
                           self.statusLabel.text = ok ? @"修改成功" : @"写入失败（地址已失效或不可写）";
                           self.statusLabel.textColor = ok ? IMEColorHex(0x34D399) : IMEColorHex(0xF87171);
                           [self reloadMatchesAndFreezes];
                       }];
}

- (void)onCellLockTapped:(UIButton *)sender {
    if (!self.engine) return;
    size_t idx = static_cast<size_t>(sender.accessibilityIdentifier.integerValue);
    if (idx >= _visibleMatches.size()) return;

    const auto m = _visibleMatches[idx];
    if (m.frozen) {
        self.engine->RemoveFreezeByAddress(m.address);
    } else if (m.readable) {
        ime::ScanValue sv;
        sv.type = m.type;
        switch (m.type) {
            case ime::ValueType::Int32:   std::memcpy(&sv.i32, m.currentBytes, sizeof(int32_t)); break;
            case ime::ValueType::Int64:   std::memcpy(&sv.i64, m.currentBytes, sizeof(int64_t)); break;
            case ime::ValueType::Float32: std::memcpy(&sv.f32, m.currentBytes, sizeof(float)); break;
            case ime::ValueType::Float64: std::memcpy(&sv.f64, m.currentBytes, sizeof(double)); break;
        }
        self.engine->AddOrUpdateFreeze(m.address, sv);
    }
    [self reloadMatchesAndFreezes];
}

- (void)onFreezeSwitchChanged:(UISwitch *)sender {
    if (!self.engine) return;
    uint64_t fid = static_cast<uint64_t>(sender.accessibilityIdentifier.longLongValue);
    self.engine->SetFreezeEnabled(fid, sender.isOn);
    [self reloadMatchesAndFreezes];
}

- (void)onFreezeDeleteTapped:(UIButton *)sender {
    if (!self.engine) return;
    uint64_t fid = static_cast<uint64_t>(sender.accessibilityIdentifier.longLongValue);
    self.engine->RemoveFreeze(fid);
    [self reloadMatchesAndFreezes];
}

@end

#pragma mark - IMEOverlayManager

@interface IMEOverlayManager ()
@property (nonatomic, strong) IMEPassthroughWindow *overlayWindow;
@property (nonatomic, strong) IMEOverlayViewController *overlayVC;
@property (nonatomic, weak, nullable) UIWindow *previousKeyWindow;
@end

@implementation IMEOverlayManager {
    std::unique_ptr<ime::MemoryEngine> _engine;
}

+ (instancetype)sharedManager {
    static IMEOverlayManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[IMEOverlayManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        auto backend = std::make_shared<ime::MachMemoryBackend>(true);
        _engine = std::make_unique<ime::MemoryEngine>(backend);
    }
    return self;
}

- (nullable UIWindowScene *)activeWindowScene {
    NSSet<UIScene *> *scenes = UIApplication.sharedApplication.connectedScenes;
    UIWindowScene *fallback = nil;
    for (UIScene *scene in scenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        if (ws.activationState == UISceneActivationStateForegroundActive) {
            return ws;
        }
        if (ws.activationState == UISceneActivationStateForegroundInactive && !fallback) {
            fallback = ws;
        }
    }
    return fallback;
}

- (void)attachIfNeeded {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindowScene *scene = [self activeWindowScene];
        if (!scene) return;

        if (!self.overlayWindow) {
            IMEPassthroughWindow *win = [[IMEPassthroughWindow alloc] initWithWindowScene:scene];
            win.windowLevel = UIWindowLevelAlert + 50;
            win.backgroundColor = UIColor.clearColor;

            IMEOverlayViewController *vc = [[IMEOverlayViewController alloc] init];
            vc.engine = self->_engine.get();
            __weak __typeof__(self) weakSelf = self;
            vc.onPanelVisibilityChanged = ^(BOOL visible) {
                __strong __typeof__(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) return;
                if (visible) {
                    for (UIWindow *w in strongSelf.overlayWindow.windowScene.windows) {
                        if (w != strongSelf.overlayWindow && w.isKeyWindow) {
                            strongSelf.previousKeyWindow = w;
                            break;
                        }
                    }
                    [strongSelf.overlayWindow makeKeyAndVisible];
                } else {
                    if (strongSelf.previousKeyWindow) {
                        [strongSelf.previousKeyWindow makeKeyWindow];
                    }
                }
            };
            win.rootViewController = vc;
            win.hidden = NO;

            self.overlayVC = vc;
            self.overlayWindow = win;
        } else if (self.overlayWindow.windowScene != scene) {
            self.overlayWindow.windowScene = scene;
            self.overlayWindow.hidden = NO;
        }
    });
}

- (void)showPanel {
    [self attachIfNeeded];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.overlayVC setPanelShown:YES animated:YES];
    });
}

- (void)hidePanel {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.overlayVC setPanelShown:NO animated:YES];
    });
}

@end
