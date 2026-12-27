#import <UIKit/UIKit.h>
#include <cstdint>
#include <cstdlib>

struct TargetGameState {
    int32_t gold;
    float hp;
    int64_t score;
    double multiplier;
};

static TargetGameState *gState = nullptr;

static UIColor *DemoHex(uint32_t rgb) {
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:1.0];
}

@interface IMEDemoViewController : UIViewController
@property (nonatomic, strong) UILabel *goldLabel;
@property (nonatomic, strong) UILabel *hpLabel;
@property (nonatomic, strong) UILabel *scoreLabel;
@property (nonatomic, strong) UILabel *multLabel;
@property (nonatomic, strong) UILabel *addrHintLabel;
@property (nonatomic, strong) UISwitch *showAddrSwitch;
@property (nonatomic, strong) NSTimer *refreshTimer;
@end

@implementation IMEDemoViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = DemoHex(0x0B0F1A);

    if (!gState) {
        gState = static_cast<TargetGameState *>(std::calloc(1, sizeof(TargetGameState)));
        gState->gold = 1000;
        gState->hp = 100.0f;
        gState->score = 9876543210LL;
        gState->multiplier = 2.5;
    }

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];

    UILabel *header = [[UILabel alloc] init];
    header.text = @"iMemEditor 真机测试靶场";
    header.textColor = DemoHex(0x00F5C4);
    header.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBold];
    [stack addArrangedSubview:header];

    UILabel *sub = [[UILabel alloc] init];
    sub.text = @"点击屏幕右侧「ME」悬浮球开始搜索并修改下方堆内存数值。\n本 App 已内嵌 iMemEditor.dylib，可直接侧载到 iPhone 16 Pro 验证。";
    sub.textColor = DemoHex(0x94A3B8);
    sub.font = [UIFont systemFontOfSize:13];
    sub.numberOfLines = 0;
    [stack addArrangedSubview:sub];

    self.goldLabel = [self addStatCardTo:stack
                                   title:@"金币 Gold (I32)"
                                 actions:@[
                                     @[@"+50", NSStringFromSelector(@selector(onGoldPlus))],
                                     @[@"-10", NSStringFromSelector(@selector(onGoldMinus))],
                                 ]];

    self.hpLabel = [self addStatCardTo:stack
                                 title:@"血量 HP (F32 · 适合测试锁定)"
                               actions:@[
                                   @[@"扣血 -12.5", NSStringFromSelector(@selector(onHpDamage))],
                                   @[@"回血 +25", NSStringFromSelector(@selector(onHpHeal))],
                               ]];

    self.scoreLabel = [self addStatCardTo:stack
                                    title:@"高分 Score (I64)"
                                  actions:@[
                                      @[@"+1000", NSStringFromSelector(@selector(onScorePlus))],
                                  ]];

    self.multLabel = [self addStatCardTo:stack
                                   title:@"倍率 Multiplier (F64)"
                                 actions:@[
                                     @[@"+0.25", NSStringFromSelector(@selector(onMultPlus))],
                                 ]];

    // Debug address reveal row
    UIStackView *debugRow = [[UIStackView alloc] init];
    debugRow.axis = UILayoutConstraintAxisHorizontal;
    debugRow.alignment = UIStackViewAlignmentCenter;
    UILabel *dbgTitle = [[UILabel alloc] init];
    dbgTitle.text = @"显示真实内存地址（核对用）";
    dbgTitle.textColor = DemoHex(0x94A3B8);
    dbgTitle.font = [UIFont systemFontOfSize:13];
    self.showAddrSwitch = [[UISwitch alloc] init];
    self.showAddrSwitch.onTintColor = DemoHex(0x00A884);
    [self.showAddrSwitch addTarget:self action:@selector(updateUI) forControlEvents:UIControlEventValueChanged];
    [debugRow addArrangedSubview:dbgTitle];
    [debugRow addArrangedSubview:self.showAddrSwitch];
    [stack addArrangedSubview:debugRow];

    self.addrHintLabel = [[UILabel alloc] init];
    self.addrHintLabel.textColor = DemoHex(0x64748B);
    self.addrHintLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    self.addrHintLabel.numberOfLines = 0;
    [stack addArrangedSubview:self.addrHintLabel];

    UIButton *resetAll = [UIButton buttonWithType:UIButtonTypeSystem];
    [resetAll setTitle:@"重置全部靶场数值" forState:UIControlStateNormal];
    [resetAll setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    resetAll.backgroundColor = DemoHex(0x334155);
    resetAll.layer.cornerRadius = 10;
    resetAll.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    [resetAll addTarget:self action:@selector(onResetAll) forControlEvents:UIControlEventTouchUpInside];
    [resetAll.heightAnchor constraintEqualToConstant:44].active = YES;
    [stack addArrangedSubview:resetAll];

    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],

        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:20],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
    ]];

    [self updateUI];
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:0.15
                                                         target:self
                                                       selector:@selector(updateUI)
                                                       userInfo:nil
                                                        repeats:YES];
}

- (void)dealloc {
    [self.refreshTimer invalidate];
}

- (UILabel *)addStatCardTo:(UIStackView *)parent title:(NSString *)title actions:(NSArray<NSArray<NSString *> *> *)actions {
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = DemoHex(0x141B2D);
    card.layer.cornerRadius = 12;
    card.layer.borderWidth = 1;
    card.layer.borderColor = DemoHex(0x23304A).CGColor;

    UIStackView *inner = [[UIStackView alloc] init];
    inner.axis = UILayoutConstraintAxisVertical;
    inner.spacing = 8;
    inner.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:inner];

    UILabel *tLbl = [[UILabel alloc] init];
    tLbl.text = title;
    tLbl.textColor = DemoHex(0x94A3B8);
    tLbl.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    [inner addArrangedSubview:tLbl];

    UILabel *vLbl = [[UILabel alloc] init];
    vLbl.textColor = UIColor.whiteColor;
    vLbl.font = [UIFont monospacedSystemFontOfSize:24 weight:UIFontWeightBold];
    [inner addArrangedSubview:vLbl];

    UIStackView *btnRow = [[UIStackView alloc] init];
    btnRow.axis = UILayoutConstraintAxisHorizontal;
    btnRow.spacing = 8;
    btnRow.distribution = UIStackViewDistributionFillEqually;
    for (NSArray<NSString *> *item in actions) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        [btn setTitle:item[0] forState:UIControlStateNormal];
        [btn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        btn.backgroundColor = DemoHex(0x2563EB);
        btn.layer.cornerRadius = 8;
        btn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        [btn addTarget:self action:NSSelectorFromString(item[1]) forControlEvents:UIControlEventTouchUpInside];
        [btn.heightAnchor constraintEqualToConstant:34].active = YES;
        [btnRow addArrangedSubview:btn];
    }
    [inner addArrangedSubview:btnRow];

    [NSLayoutConstraint activateConstraints:@[
        [inner.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [inner.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [inner.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [inner.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
    ]];

    [parent addArrangedSubview:card];
    return vLbl;
}

- (void)updateUI {
    self.goldLabel.text = [NSString stringWithFormat:@"%d", gState->gold];
    self.hpLabel.text = [NSString stringWithFormat:@"%.2f", gState->hp];
    self.scoreLabel.text = [NSString stringWithFormat:@"%lld", gState->score];
    self.multLabel.text = [NSString stringWithFormat:@"%.4f", gState->multiplier];

    if (self.showAddrSwitch.isOn) {
        self.addrHintLabel.text = [NSString stringWithFormat:
            @"Gold  : 0x%llX\nHP    : 0x%llX\nScore : 0x%llX\nMult  : 0x%llX",
            static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&gState->gold)),
            static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&gState->hp)),
            static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&gState->score)),
            static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&gState->multiplier))];
    } else {
        self.addrHintLabel.text = @"";
    }
}

- (void)onGoldPlus  { gState->gold += 50; [self updateUI]; }
- (void)onGoldMinus { gState->gold -= 10; [self updateUI]; }
- (void)onHpDamage  { gState->hp -= 12.5f; [self updateUI]; }
- (void)onHpHeal    { gState->hp += 25.0f; [self updateUI]; }
- (void)onScorePlus { gState->score += 1000; [self updateUI]; }
- (void)onMultPlus  { gState->multiplier += 0.25; [self updateUI]; }
- (void)onResetAll  {
    gState->gold = 1000;
    gState->hp = 100.0f;
    gState->score = 9876543210LL;
    gState->multiplier = 2.5;
    [self updateUI];
}

@end

@interface IMEDemoSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation IMEDemoSceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(__unused UISceneSession *)session options:(__unused UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    UIWindowScene *ws = (UIWindowScene *)scene;
    self.window = [[UIWindow alloc] initWithWindowScene:ws];
    self.window.rootViewController = [[IMEDemoViewController alloc] init];
    [self.window makeKeyAndVisible];
}

@end

@interface IMEDemoAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation IMEDemoAppDelegate
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([IMEDemoAppDelegate class]));
    }
}
