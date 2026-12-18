// KeyboardBar.dylib 1.1.1 — 逆向还原源码 (Objective-C, ARC)
// 目标: 拦截 UIKeyboardDockView 的 layoutSubviews / didMoveToWindow，
//       在键盘底栏加一行 5 个按钮: 全选 / 复制 / 粘贴 / 换行 / 收起。
// 说明: 变量名按行为还原；二进制中所有常量、选择器、日志文案均逐一对应。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <os/log.h>
#include <float.h>

static IMP gOrigLayoutSubviews = NULL;   // 0x144c0
static IMP gOrigDidMoveToWindow = NULL;  // 0x144c8
static BOOL gInLayout = NO;              // 0x144f0
static char gAssocKey;                   // 0x144f1 (association key)

static void KBPerformAction(SEL action, id sender);
static void KBMoveCursor(NSInteger offset);

#pragma mark - 日志 & 默认标题颜色 (lazy once)

static os_log_t KBLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create("com.unknown.keyboardbar", "tweak");
    });
    return log;
}

// 默认按钮文字颜色: 深色模式 白色 0.85 / 浅色模式 0.3 (动态颜色)
static UIColor *KBDefaultTitleColor(void) {
    static UIColor *color;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        color = [UIColor colorWithDynamicProvider:^UIColor * _Nonnull(UITraitCollection * _Nonnull traits) {
            CGFloat white = (traits.userInterfaceStyle == UIUserInterfaceStyleDark) ? 0.85 : 0.3;
            return [UIColor colorWithWhite:white alpha:1.0];
        }];
    });
    return color;
}

#pragma mark - KBKeyboardBar

@interface KBKeyboardBar : UIView {
    NSArray *_buttons;          // +0x08
    UIColor *_titleColor;       // +0x10
    BOOL _kbLandscape;          // +0x18
    double _kbLeftEdge;         // +0x20
    double _kbRightEdge;        // +0x28
    CGRect _kbLeftColumn;       // +0x30
    CGRect _kbRightColumn;      // +0x50
}
@property (nonatomic) double kbLeftEdge;
@property (nonatomic) double kbRightEdge;
@property (nonatomic) BOOL kbLandscape;
@property (nonatomic) CGRect kbLeftColumn;
@property (nonatomic) CGRect kbRightColumn;
- (void)kbApplyTitleColor:(UIColor *)color;
- (void)kbBarButtonTapped:(UIButton *)sender;
@end

@implementation KBKeyboardBar

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.autoresizingMask = 0;

        NSArray<NSString *> *titles = @[@"全选", @"复制", @"粘贴", @"左移", @"右移", @"收起"];
        NSMutableArray *buttons = [NSMutableArray arrayWithCapacity:titles.count];
        for (NSUInteger i = 0; i < titles.count; i++) {
            UIButton *button = [UIButton buttonWithType:(UIButtonType)1]; // UIButtonTypeSystem
            button.tag = (NSInteger)(i + 1);
            button.exclusiveTouch = YES;
            [button setTitle:titles[i] forState:UIControlStateNormal];

            button.titleLabel.font = [UIFont systemFontOfSize:15.0];
            button.titleLabel.lineBreakMode = (NSLineBreakMode)2; // UILineBreakModeTailTruncation
            button.accessibilityLabel = titles[i];

            [button setTitleColor:KBDefaultTitleColor() forState:UIControlStateNormal];
            [button addTarget:self
                       action:@selector(kbBarButtonTapped:)
             forControlEvents:(UIControlEvents)0x40]; // UIControlEventTouchUpInside

            [self addSubview:button];
            [buttons addObject:button];
        }
        _buttons = buttons;
    }
    return self;
}

- (void)kbApplyTitleColor:(UIColor *)color {
    if (!color) return;
    if (_titleColor && [_titleColor isEqual:color]) return;
    _titleColor = color;
    for (UIButton *button in _buttons) {
        [button setTitleColor:color forState:UIControlStateNormal];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];

    NSUInteger count = _buttons.count;
    if (count == 0) return;

    CGFloat height = CGRectGetHeight(self.bounds);   // 单行布局时的按钮高度

    // 仅当「横屏分栏模式」且正好 6 个按钮时，才用左右两列布局
    if (_kbLandscape && _buttons.count == 6 &&
        CGRectGetHeight(_kbLeftColumn) > 20.0 &&
        CGRectGetHeight(_kbRightColumn) > 20.0) {

        CGRect leftCol  = _kbLeftColumn;
        CGRect rightCol = _kbRightColumn;

        CGFloat colH = CGRectGetHeight(rightCol);
        CGFloat btnH = fmin(colH * 0.3, 40.0);

        // 右列放 0/1/2 (全选/复制/粘贴)
        CGFloat rMinX = CGRectGetMinX(rightCol);
        CGFloat rMinY = CGRectGetMinY(rightCol);
        CGFloat rW    = CGRectGetWidth(rightCol);

        CGFloat y0 = rMinY + colH * 0.19  - btnH * 0.5;
        CGFloat y1 = rMinY + colH * 0.535 - btnH * 0.5;
        CGFloat y2 = rMinY + colH * 0.88  - btnH * 0.5;

        UIButton *b0 = _buttons[0];
        b0.frame = CGRectMake(rMinX, y0, rW, btnH);

        UIButton *b1 = _buttons[1];
        b1.frame = CGRectMake(CGRectGetMinX(rightCol), y1, rW, btnH);

        UIButton *b2 = _buttons[2];
        b2.frame = CGRectMake(CGRectGetMinX(rightCol), y2, CGRectGetWidth(rightCol), btnH);

        // 左列放 3/4/5 (左移/右移/收起)，纵向 y0 / y1 / y2
        CGFloat lMinX = CGRectGetMinX(leftCol);
        CGFloat lW    = CGRectGetWidth(leftCol);

        UIButton *b3 = _buttons[3];
        b3.frame = CGRectMake(lMinX, y0, lW, btnH);

        UIButton *b4 = _buttons[4];
        b4.frame = CGRectMake(CGRectGetMinX(leftCol), y1, CGRectGetWidth(leftCol), btnH);

        UIButton *b5 = _buttons[5];
        b5.frame = CGRectMake(CGRectGetMinX(leftCol), y2, CGRectGetWidth(leftCol), btnH);
        return;
    }

    // ---------- 单行横向排布 ----------
    double leftEdge  = _kbLeftEdge;
    double rightEdge = _kbRightEdge;
    if (rightEdge - leftEdge < 80.0) {
        double w = CGRectGetWidth(self.bounds);
        leftEdge  = w * 0.19;
        rightEdge = w * 0.81;
    }

    NSUInteger n = MIN(count, (NSUInteger)8);
    CGFloat widths[8] = {0};
    CGFloat total = 0;
    for (NSUInteger i = 0; i < n; i++) {
        UIButton *button = _buttons[i];
        CGFloat w = [button sizeThatFits:CGSizeMake(DBL_MAX, height)].width;
        widths[i] = w;
        total += w;
    }

    // 按 n 个按钮平分剩余空间（而不是 n-1 个间隙），让整行严格落在
    // [leftEdge, rightEdge] 内、左右对称，不再向右溢出。
    CGFloat extra = (rightEdge - leftEdge - total) / (CGFloat)n;
    extra = fmax(extra, 0.0);

    CGFloat x = leftEdge;
    for (NSUInteger i = 0; i < n; i++) {
        UIButton *button = _buttons[i];
        button.frame = CGRectMake(x, 0, widths[i] + extra, height);
        x += extra + widths[i];
    }
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    BOOL narrow = NO;
    if (!_kbLandscape) {
        narrow = (_kbRightEdge - _kbLeftEdge) > 80.0;
    }

    for (UIButton *button in _buttons) {
        CGRect r = CGRectInset(button.frame, -6.0, 0.0);
        if (narrow) {
            if (r.origin.x < _kbLeftEdge) r.origin.x = _kbLeftEdge;
            if (CGRectGetMaxX(r) > _kbRightEdge) {
                r.size.width = fmax(_kbRightEdge - r.origin.x, 0.0);
            }
        }
        if (CGRectContainsPoint(r, point)) return button;
    }

    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self) hit = nil;   // 空白区域不拦截触摸
    return hit;
}

- (void)kbBarButtonTapped:(UIButton *)sender {
    switch (sender.tag) {
        case 1:
            KBPerformAction(NSSelectorFromString(@"selectAll:"), nil);
            return;
        case 2:
            KBPerformAction(NSSelectorFromString(@"copy:"), nil);
            return;
        case 3:
            KBPerformAction(NSSelectorFromString(@"paste:"), nil);
            return;
        case 4:
            KBMoveCursor(-1);
            return;
        case 5:
            KBMoveCursor(1);
            return;
        case 6: {
            UIApplication *app = [UIApplication sharedApplication];
            BOOL handled = [app sendAction:@selector(resignFirstResponder)
                                       to:nil from:nil forEvent:nil];
            os_log(KBLog(), "KeyboardBar resignFirstResponder handled=%{public}d", handled);

            for (UIScene *scene in app.connectedScenes.allObjects) {
                if (![scene isKindOfClass:[UIWindowScene class]]) continue;
                for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                    if (window.windowLevel != UIWindowLevelNormal) continue;
                    BOOL ended = [window endEditing:YES];
                    if (ended) {
                        os_log(KBLog(), "KeyboardBar endEditing %{public}s",
                               object_getClassName(window));
                    }
                }
            }
            return;
        }
        default:
            return;
    }
}

// @synthesize 生成自定义 getter/setter (偏移与二进制一致)
@synthesize kbLeftEdge = _kbLeftEdge;
@synthesize kbRightEdge = _kbRightEdge;
@synthesize kbLandscape = _kbLandscape;
@synthesize kbLeftColumn = _kbLeftColumn;
@synthesize kbRightColumn = _kbRightColumn;

@end

#pragma mark - 光标左右移动

static UIResponder *KBFirstResponderInView(UIView *view) {
    if (view.isFirstResponder) return view;
    for (UIView *sub in view.subviews) {
        UIResponder *r = KBFirstResponderInView(sub);
        if (r) return r;
    }
    return nil;
}

static UIResponder *KBFirstResponder(void) {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            UIResponder *r = KBFirstResponderInView(window);
            if (r) return r;
        }
    }
    return nil;
}

// offset = -1 左移一格，+1 右移一格
static void KBMoveCursor(NSInteger offset) {
    UIResponder *responder = KBFirstResponder();
    if (![responder conformsToProtocol:@protocol(UITextInput)]) return;

    id<UITextInput> input = (id<UITextInput>)responder;
    UITextRange *range = input.selectedTextRange;
    if (!range) return;

    UITextPosition *base = (offset < 0) ? range.start : range.end;
    UITextPosition *pos = [input positionFromPosition:base offset:offset];
    if (!pos) return;

    input.selectedTextRange = [input textRangeFromPosition:pos toPosition:pos];
}

#pragma mark - 动作派发

static void KBPerformAction(SEL action, id sender) {
    BOOL handled = [[UIApplication sharedApplication] sendAction:action
                                                              to:nil
                                                            from:sender
                                                        forEvent:nil];
    os_log(KBLog(), "KeyboardBar %{public}s handled=%{public}d",
           sel_getName(action), handled);
}

#pragma mark - 查找键盘内部的 Dock 视图

// 递归收集子视图: 先找名字含 "DockItem" 且不含 "Button" 的视图；
// 找不到时再放宽到 "DockItemButton"。最大递归深度 4。
static void KBCollectDockItems(UIView *view, NSMutableArray *out,
                               BOOL allowButtonName, NSUInteger depth) {
    if (depth > 4) return;
    for (UIView *sub in view.subviews) {
        NSString *className = NSStringFromClass([sub class]);
        BOOL accept = NO;
        if ([className containsString:@"DockItem"]) {
            if (![className containsString:@"Button"]) {
                accept = YES;
            } else if (allowButtonName && [className containsString:@"DockItemButton"]) {
                accept = YES;
            }
        } else if (allowButtonName && [className containsString:@"DockItemButton"]) {
            accept = YES;
        }

        if (accept) {
            if (!sub.isHidden &&
                CGRectGetWidth(sub.bounds) > 1.0 &&
                CGRectGetHeight(sub.bounds) > 1.0) {
                [out addObject:sub];
                continue;   // 已收录就不再往下钻
            }
        }
        KBCollectDockItems(sub, out, allowButtonName, depth + 1);
    }
}

// 从子视图里找中性色 tintColor (给按钮文字配色)。
// 只看 UIImageView 子视图的 tintColor；找不到再看 view 自身的 tintColor。
// 要求饱和度 < 0.15 且 alpha > 0.5，否则返回 nil。
static UIColor *KBFindTintColor(UIView *view) {
    UIColor *found = nil;
    for (UIView *sub in view.subviews) {
        if (![sub isKindOfClass:[UIImageView class]]) continue;
        UIColor *c = sub.tintColor;
        if (!c) continue;
        found = c;
        break;
    }
    if (!found) found = view.tintColor;
    if (!found) return nil;

    CGFloat h = 0, s = 0, b = 0, a = 0;
    if (![found getHue:&h saturation:&s brightness:&b alpha:&a]) return nil;
    if (s >= 0.15) return nil;
    if (a <= 0.5) return nil;
    return found;
}

// 找第一个高度 > 1 的 UIImageView 子视图，返回它在 target 坐标系里的 midY；
// 找不到则用 view 自身在 target 里的 midY 再减 6.5。
static CGFloat KBFindMidY(UIView *view, UIView *target) {
    for (UIView *sub in view.subviews) {
        if (![sub isKindOfClass:[UIImageView class]]) continue;
        if (CGRectGetHeight(sub.bounds) <= 1.0) continue;
        return CGRectGetMidY([sub convertRect:sub.bounds toView:target]);
    }
    return CGRectGetMidY([view convertRect:view.bounds toView:target]) - 6.5;
}

#pragma mark - 核心布局: 把 KBKeyboardBar 挂到键盘 Dock 视图上

static void KBLayoutBar(UIView *host) {
    if (!host) return;
    if (gInLayout) return;   // 防重入

    CGRect hostBounds = host.bounds;
    if (CGRectGetWidth(hostBounds) < 1.0) return;
    if (CGRectGetHeight(hostBounds) < 1.0) return;

    gInLayout = YES;

    KBKeyboardBar *bar = objc_getAssociatedObject(host, &gAssocKey);
    if (!bar) {
        bar = [[KBKeyboardBar alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(host, &gAssocKey, bar, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [host addSubview:bar];
    } else if (bar.superview != host) {
        [host addSubview:bar];
    }
    [host bringSubviewToFront:bar];

    // 收集键盘里的 Dock 子视图
    NSMutableArray *items = [NSMutableArray array];
    KBCollectDockItems(host, items, NO, 0);
    if (items.count == 0) {
        KBCollectDockItems(host, items, YES, 0);
    }

    CGRect leftMostRect = CGRectZero, rightMostRect = CGRectZero;
    UIView *leftMost = nil, *rightMost = nil;
    CGFloat minY = 0, maxY = 0;

    for (UIView *v in items) {
        CGRect r = [v convertRect:v.bounds toView:host];

        if (!leftMost || CGRectGetMinX(r) < CGRectGetMinX(leftMostRect)) {
            leftMost = v;
            leftMostRect = r;
        }
        if (!rightMost || CGRectGetMaxX(r) > CGRectGetMaxX(rightMostRect)) {
            rightMost = v;
            rightMostRect = r;
        }
        if (minY == 0 || CGRectGetMinY(r) < minY) minY = CGRectGetMinY(r);
        if (CGRectGetMaxY(r) > maxY) maxY = CGRectGetMaxY(r);
    }

    CGFloat hostHeight = CGRectGetHeight(host.bounds);
    CGFloat barHeight = maxY;
    if (maxY - minY < 20.0) {
        barHeight = hostHeight;
        minY = barHeight - 68.0;
    }
    if (barHeight > hostHeight) barHeight = hostHeight;
    CGFloat hostWidth = CGRectGetWidth(host.bounds);

    // 左右两组 DockItem 之间间隔 >= 120 时，进入「双列模式」
    BOOL hasColumns = NO;
    if (leftMost && rightMost && leftMost != rightMost &&
        (CGRectGetMinX(rightMostRect) - CGRectGetMaxX(leftMostRect)) >= 120.0) {

        [bar setKbLeftEdge:CGRectGetMaxX(leftMostRect)];
        [bar setKbRightEdge:CGRectGetMinX(rightMostRect)];
        [bar setKbLeftColumn:CGRectMake(CGRectGetMinX(leftMostRect), 0,
                                        CGRectGetWidth(leftMostRect),
                                        CGRectGetMinY(leftMostRect))];
        [bar setKbRightColumn:CGRectMake(CGRectGetMinX(rightMostRect), 0,
                                         CGRectGetWidth(rightMostRect),
                                         CGRectGetMinY(rightMostRect))];

        UIColor *titleColor = KBFindTintColor(leftMost);
        if (!titleColor) titleColor = KBFindTintColor(rightMost);
        [bar kbApplyTitleColor:titleColor];
        hasColumns = YES;
    } else {
        [bar setKbLeftEdge:0.0];
        [bar setKbRightEdge:0.0];
        [bar setKbLeftColumn:CGRectZero];
        [bar setKbRightColumn:CGRectZero];
        [bar kbApplyTitleColor:nil];
    }

    // ---- 是否显示 ----
    if (hostWidth < 160.0) goto hide;

    CGFloat baseY = fmax(minY, 0.0);
    CGFloat avail = barHeight - baseY;
    if (avail < 20.0) goto hide;
    if (host.isHidden) goto hide;
    if (host.window == nil) goto hide;
    if (host.alpha < 0.05) goto hide;

    {
        UIWindow *window = host.window;
        BOOL landscape = NO;
        if (window.windowScene) {
            UIInterfaceOrientation o = window.windowScene.interfaceOrientation;
            landscape = (o == UIInterfaceOrientationLandscapeLeft ||
                         o == UIInterfaceOrientationLandscapeRight);
        } else if (window) {
            landscape = CGRectGetWidth(window.bounds) > CGRectGetHeight(window.bounds);
        }

        [bar setKbLandscape:(hasColumns && landscape)];

        if (bar.kbLandscape) {
            // 横屏分栏: 铺满整行 (高度 = baseY，与原版一致)
            [bar setHidden:NO];
            [bar setFrame:CGRectMake(0, 0, hostWidth, baseY)];
            [bar setNeedsLayout];
            goto cleanup;
        }

        [bar setKbLandscape:NO];

        CGFloat center;
        if (hasColumns) {
            CGFloat y1 = KBFindMidY(leftMost, host);
            CGFloat y2 = KBFindMidY(rightMost, host);
            center = (y1 + y2) * 0.5;
        } else {
            center = (baseY + barHeight) * 0.5;
        }

        CGFloat h = fmin(avail, 44.0);
        CGFloat half = h * 0.5;
        if (center - half < 0) center = half;

        [bar setHidden:NO];
        [bar setFrame:CGRectMake(0, center - half, hostWidth, h)];
        [bar setNeedsLayout];
    }
    goto cleanup;

hide:
    [bar setHidden:YES];
    [bar setFrame:CGRectZero];

cleanup:
    gInLayout = NO;
}

#pragma mark - Hook 安装

static BOOL KBInstallHook(Class cls, SEL sel, IMP replacement, IMP *orig) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    BOOL found = NO;
    for (unsigned int i = 0; i < count; i++) {
        if (sel_isEqual(method_getName(methods[i]), sel)) {
            found = YES;
            break;
        }
    }
    if (methods) free(methods);

    if (!found) {
        os_log(KBLog(), "KeyboardBar %{public}s -%{public}s is inherited, not hooked",
               class_getName(cls), sel_getName(sel));
        return NO;
    }
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return NO;
    *orig = method_setImplementation(method, replacement);
    return YES;
}

static void KBLayoutSubviewsHook(id self, SEL _cmd) {
    if (gOrigLayoutSubviews) {
        ((void (*)(id, SEL))gOrigLayoutSubviews)(self, _cmd);
    }
    KBLayoutBar(self);
}

static void KBDidMoveToWindowHook(id self, SEL _cmd) {
    if (gOrigDidMoveToWindow) {
        ((void (*)(id, SEL))gOrigDidMoveToWindow)(self, _cmd);
    }
    if ([(UIView *)self window] != nil) {
        KBLayoutBar(self);
    } else {
        UIView *bar = objc_getAssociatedObject(self, &gAssocKey);
        [bar setHidden:YES];
    }
}

__attribute__((constructor))
static void KBInitialize(void) {
    os_log(KBLog(), "ApelinLoaded %{public}s in %{public}s",
           "af2236a3-2e49-4cc5-8ab7-c299112d9654", getprogname());

    Class dockViewClass = objc_getClass("UIKeyboardDockView");
    if (!dockViewClass) {
        os_log(KBLog(), "KeyboardBar UIKeyboardDockView missing in %{public}s", getprogname());
        return;
    }

    BOOL layoutHooked = KBInstallHook(dockViewClass, @selector(layoutSubviews),
                                      (IMP)KBLayoutSubviewsHook, &gOrigLayoutSubviews);
    BOOL didMoveHooked = KBInstallHook(dockViewClass, @selector(didMoveToWindow),
                                       (IMP)KBDidMoveToWindowHook, &gOrigDidMoveToWindow);

    os_log(KBLog(), "KeyboardBar hooks layout=%d didMoveToWindow=%d in %{public}s",
           layoutHooked, didMoveHooked, getprogname());
}
