// ----------------------------------------------------------------------------
// The iPad's sidebar
// ----------------------------------------------------------------------------
// It stands beside the tab controller while an app uses pins, folders, drags or a button in its sidebar, and there is room
// for it (`ui_ios_wants_sidebar`). The tab controller keeps every page and its state, with its bar hidden.
//
// Cards are section 0, all other rows section 1. As on the Mac a dragged row leaves the list, a dashed slot takes its place
// and follows the finger, and what the slot stands between at the end is the move.

#include "../../mac/bloodkit_sidebar_tree.h"
#include "../../mac/bloodkit_ui_tokens.h"

static const CGFloat BKSidebarWidth = 304.0;
static const CGFloat BKSidebarInset = 14.0; // of cards and rows in the panel
static const CGFloat BKSidebarGap = 10.0;
static const CGFloat BKSidebarCardRadius = BK_RADIUS_IOS_CARD - 14.0; // the same middle as the panel's corners, 14 pt further out
static const CGFloat BKSidebarRowRadius = 12.0;

// Items of the collection view: a row by its id, and what is not a row of the app above that
enum { BK_MSBL_ITEM_SLOT = 101 };
static const uint64_t BKSidebarCardBit = 1ull << 32, BKSidebarCardSlot = 2ull << 32, BKSidebarRowSlot = 3ull << 32;

@interface BKIOSSidebarNode : BKSidebarItem
@property (nonatomic, assign) BOOL expanded;
@property (nonatomic, assign) BOOL appExpanded; // what the app last said
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *symbol;
@property (nonatomic, copy) NSString *badge;
@property (nonatomic, strong) UIColor *tint; // nil for the app's
@property (nonatomic, assign) uint32_t imageTex;
@property (nonatomic, strong) NSData *menu; // BkContextMenuItem
@end
@implementation BKIOSSidebarNode
@end

typedef NS_ENUM(NSInteger, BKIOSSlotLook) {
    BKIOSSlotGap,  // the dragged row lands here
    BKIOSSlotHint, // it could be dropped here
    BKIOSSlotRing, // around the row it is dropped on
};

/// A dashed rounded outline.
@interface BKIOSSidebarSlotView : UIView
@property (nonatomic, assign) BKIOSSlotLook look;
@property (nonatomic, assign) CGFloat radius;
@property (nonatomic, copy) NSString *caption;
@end
@implementation BKIOSSidebarSlotView {
    UILabel *_label;
}
+ (Class)layerClass { return CAShapeLayer.class; }
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = NO;
    _radius = BKSidebarRowRadius;
    _label = [UILabel new];
    _label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _label.adjustsFontForContentSizeCategory = YES;
    _label.adjustsFontSizeToFitWidth = YES;
    _label.minimumScaleFactor = 0.6;
    _label.textColor = UIColor.secondaryLabelColor;
    _label.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_label];
    [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withAction:@selector(ink)];
    return self;
}
- (void)setLook:(BKIOSSlotLook)look { _look = look; [self ink]; }
- (void)setCaption:(NSString *)caption { _caption = [caption copy]; _label.text = caption; }
- (void)tintColorDidChange { [super tintColorDidChange]; [self ink]; }
- (void)ink {
    CAShapeLayer *l = (CAShapeLayer *)self.layer;
    BOOL hint = _look == BKIOSSlotHint, ring = _look == BKIOSSlotRing;
    UIColor *c = [(hint ? UIColor.labelColor : self.tintColor) resolvedColorWithTraitCollection:self.traitCollection];
    l.fillColor = [c colorWithAlphaComponent:hint ? 0.05 : ring ? 0.10 : 0.16].CGColor;
    l.strokeColor = [c colorWithAlphaComponent:hint ? 0.28 : ring ? 0.95 : 0.65].CGColor;
    l.lineWidth = 1.5;
    l.lineDashPattern = @[@4, @3];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect r = CGRectInset(self.bounds, 1.0, 1.0);
    ((CAShapeLayer *)self.layer).path = CGRectIsEmpty(r) || CGRectIsNull(r) ? nil : [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:fmin(_radius, r.size.height * 0.5)].CGPath;
    _label.frame = CGRectInset(self.bounds, 12.0, 0.0);
}
@end

@interface BKIOSSidebarSlotCell : UICollectionViewCell
@property (nonatomic, readonly) BKIOSSidebarSlotView *slot;
@end
@implementation BKIOSSidebarSlotCell
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _slot = [[BKIOSSidebarSlotView alloc] initWithFrame:self.contentView.bounds];
    _slot.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.contentView addSubview:_slot];
    return self;
}
- (UICollectionViewLayoutAttributes *)preferredLayoutAttributesFittingAttributes:(UICollectionViewLayoutAttributes *)a {
    if (a.indexPath.section == 0) return a; // the grid has one size for all
    a = [a copy];
    CGRect f = a.frame;
    f.size.height = [UIFontMetrics.defaultMetrics scaledValueForValue:44.0 compatibleWithTraitCollection:self.traitCollection];
    a.frame = f;
    return a;
}
@end

static BOOL bk_sidebar_works(BKIOSSidebarNode *n) { return n.imageTex == 0u && [n.symbol isEqualToString:@"bk.working"]; }
static UIFont *bk_sidebar_name_font(BOOL card, UITraitCollection *t) {
    UIFont *f = [UIFont preferredFontForTextStyle:card ? UIFontTextStyleSubheadline : UIFontTextStyleBody compatibleWithTraitCollection:t];
    return card ? [UIFont systemFontOfSize:f.pointSize weight:UIFontWeightSemibold] : f;
}
static UIFont *bk_sidebar_count_font(BOOL card, UITraitCollection *t) {
    return [UIFont preferredFontForTextStyle:card ? UIFontTextStyleTitle3 : UIFontTextStyleBody compatibleWithTraitCollection:t];
}

/// Symbol, count and name, as a card or as a row. The cards are made of it, and the picture under the finger.
/// A card has two lines for the name, and the grid that moves in place of the symbol while its destination works.
@interface BKIOSSidebarPlate : UIView
@property (nonatomic, readonly) UIImageView *icon;
@property (nonatomic, readonly) UILabel *name;
@property (nonatomic, readonly) UILabel *count;
@property (nonatomic, readonly) BKIOSPulseGridView *pulse;
@property (nonatomic, assign) BOOL asCard;
- (void)showNode:(BKIOSSidebarNode *)n image:(UIImage *)image filled:(BOOL)filled;
@end
@implementation BKIOSSidebarPlate
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    _icon = [UIImageView new];
    _icon.contentMode = UIViewContentModeCenter;
    _name = [UILabel new];
    _count = [UILabel new];
    for (UILabel *l in @[_name, _count]) l.adjustsFontForContentSizeCategory = NO; // sized with the card, see showNode:
    _count.adjustsFontSizeToFitWidth = YES;
    _count.minimumScaleFactor = 0.5;
    for (UIView *v in @[_icon, _name, _count]) [self addSubview:v];
    return self;
}
- (void)showNode:(BKIOSSidebarNode *)n image:(UIImage *)image filled:(BOOL)filled {
    UITraitCollection *t = self.traitCollection;
    UIFont *count = bk_sidebar_count_font(_asCard, t);
    _name.font = bk_sidebar_name_font(_asCard, t);
    _name.numberOfLines = _asCard ? 2 : 1;
    _count.font = [UIFont monospacedDigitSystemFontOfSize:count.pointSize weight:_asCard ? UIFontWeightBold : UIFontWeightRegular];
    _name.text = n.label;
    _count.text = n.badge.length > 0u ? n.badge : _asCard && (n.flags & BK_MSBL_IFLAG_COUNTS) != 0u ? @"0" : @"";
    UIColor *ink = filled ? UIColor.whiteColor : (n.flags & BK_MSBL_IFLAG_DISABLED) != 0u ? UIColor.tertiaryLabelColor : UIColor.labelColor;
    _name.textColor = ink;
    _count.textColor = _asCard || filled ? ink : UIColor.secondaryLabelColor;
    _icon.tintColor = filled ? UIColor.whiteColor : n.tint; // nil is the app's
    BOOL works = !image && bk_sidebar_works(n);
    if (works && !_pulse) {
        _pulse = [[BKIOSPulseGridView alloc] initWithFrame:CGRectZero];
        _pulse.isAccessibilityElement = NO; // the card says it
        [self addSubview:_pulse];
    }
    _pulse.bkColor = filled ? UIColor.whiteColor : n.tint ?: self.tintColor;
    if (_pulse && _pulse.hidden == works) _pulse.hidden = !works;
    _icon.hidden = works;
    _icon.image = works ? nil : image ?: [UIImage systemImageNamed:n.symbol withConfiguration:[UIImageSymbolConfiguration configurationWithFont:count scale:UIImageSymbolScaleMedium]];
    self.layer.cornerRadius = _asCard ? BKSidebarCardRadius : BKSidebarRowRadius;
    [self setNeedsLayout];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize s = self.bounds.size;
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat pad = 13.0;
    CGFloat dots = ceil(_count.font.pointSize);
    CGSize icon = _icon.hidden ? CGSizeMake(dots, dots) : [_icon sizeThatFits:s], count = [_count sizeThatFits:s];
    CGFloat iconW = fmax(icon.width, _asCard ? 0.0 : 28.0), topH = fmax(icon.height, count.height);
    CGFloat nameX = _asCard ? pad : pad + iconW + 10.0;
    count.width = fmin(count.width, fmax(0.0, s.width - 2.0 * pad - iconW - 6.0));
    CGFloat nameW = fmax(0.0, s.width - nameX - pad - (_asCard ? 0.0 : count.width + 6.0));
    CGSize name = [_name sizeThatFits:CGSizeMake(nameW, CGFLOAT_MAX)];
    CGFloat midTop = _asCard ? pad + topH * 0.5 : s.height * 0.5, midName = _asCard ? s.height - pad - name.height * 0.5 + 1.0 : s.height * 0.5;
    CGRect i = CGRectMake(pad, midTop - icon.height * 0.5, iconW, icon.height), n = CGRectMake(nameX, midName - name.height * 0.5, nameW, name.height),
           c = CGRectMake(s.width - pad - count.width, midTop - count.height * 0.5, count.width, count.height);
    CGRect (^side)(CGRect) = ^(CGRect r) { return rtl ? CGRectMake(s.width - CGRectGetMaxX(r), r.origin.y, r.size.width, r.size.height) : r; };
    _icon.frame = side(i);
    _pulse.frame = CGRectMake(rtl ? s.width - pad - icon.width : pad, i.origin.y, icon.width, icon.height);
    _name.frame = side(n);
    _count.frame = side(c);
    _name.textAlignment = rtl ? NSTextAlignmentRight : NSTextAlignmentLeft;
}
@end

@interface BKIOSSidebarCardCell : UICollectionViewCell
@property (nonatomic, readonly) BKIOSSidebarPlate *plate;
@property (nonatomic, strong) BKIOSSidebarNode *node;
@property (nonatomic, strong) UIImage *picture;
@end
@implementation BKIOSSidebarCardCell
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _plate = [[BKIOSSidebarPlate alloc] initWithFrame:self.contentView.bounds];
    _plate.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _plate.asCard = YES;
    [self.contentView addSubview:_plate];
    self.isAccessibilityElement = YES;
    UIPointerInteraction *pointer = [[UIPointerInteraction alloc] initWithDelegate:nil];
    [self addInteraction:pointer];
    return self;
}
- (UICollectionViewLayoutAttributes *)preferredLayoutAttributesFittingAttributes:(UICollectionViewLayoutAttributes *)a { return a; }
- (void)setNode:(BKIOSSidebarNode *)node { _node = node; [self setNeedsUpdateConfiguration]; }
- (void)updateConfigurationUsingState:(UICellConfigurationState *)state {
    [super updateConfigurationUsingState:state];
    BOOL filled = state.isSelected && !state.isDisabled;
    [_plate showNode:_node image:_picture filled:filled];
    UIColor *plain = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
        return t.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithWhite:1.0 alpha:0.10] : [UIColor colorWithWhite:0.0 alpha:0.05];
    }];
    _plate.backgroundColor = filled ? self.tintColor : plain;
    _plate.alpha = state.isHighlighted && !filled ? 0.7 : 1.0;
    self.accessibilityLabel = _node.label;
    NSString *count = _plate.count.text.length > 0u ? _plate.count.text : nil;
    self.accessibilityValue = !bk_sidebar_works(_node) ? count : count ? [count stringByAppendingString:@", Working"] : @"Working";
    UIAccessibilityTraits traits = UIAccessibilityTraitButton;
    if (state.isSelected) traits |= UIAccessibilityTraitSelected;
    if ((_node.flags & BK_MSBL_IFLAG_DISABLED) != 0u) traits |= UIAccessibilityTraitNotEnabled;
    self.accessibilityTraits = traits;
}
- (void)tintColorDidChange { [super tintColorDidChange]; [self setNeedsUpdateConfiguration]; }
@end

/// A row of the list. While its destination works, the grid that moves lies where the symbol would.
@interface BKIOSSidebarRowCell : UICollectionViewListCell
@property (nonatomic, readonly) BKIOSPulseGridView *pulse;
- (void)showWorking:(BOOL)works;
@end
@implementation BKIOSSidebarRowCell
+ (UIImage *)room {
    static UIImage *img;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        img = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(20.0, 20.0)] imageWithActions:^(UIGraphicsImageRendererContext *c) { (void)c; }];
    });
    return img;
}
/// After the row has its contentConfiguration, with `room` as the image if it works.
- (void)showWorking:(BOOL)works {
    UIListContentView *content = [self.contentView isKindOfClass:UIListContentView.class] ? (UIListContentView *)self.contentView : nil;
    UILayoutGuide *at = works ? content.imageLayoutGuide : nil;
    if (_pulse && (!at || _pulse.superview != content)) {
        [_pulse removeFromSuperview];
        _pulse = nil;
    }
    if (at && !_pulse) {
        _pulse = [[BKIOSPulseGridView alloc] initWithFrame:CGRectZero];
        _pulse.translatesAutoresizingMaskIntoConstraints = NO;
        [content addSubview:_pulse];
        [NSLayoutConstraint activateConstraints:@[
            [_pulse.centerXAnchor constraintEqualToAnchor:at.centerXAnchor], [_pulse.centerYAnchor constraintEqualToAnchor:at.centerYAnchor],
            [_pulse.widthAnchor constraintEqualToConstant:20.0], [_pulse.heightAnchor constraintEqualToConstant:20.0],
        ]];
    }
    [self setNeedsUpdateConfiguration];
}
- (void)updateConfigurationUsingState:(UICellConfigurationState *)state {
    [super updateConfigurationUsingState:state];
    if (!_pulse) return;
    UIListContentConfiguration *c = [(UIListContentConfiguration *)self.contentConfiguration updatedConfigurationForState:state];
    _pulse.bkColor = [c.imageProperties resolvedTintColorForTintColor:self.tintColor];
}
@end

@interface BKIOSSidebarHeading : UICollectionReusableView
@property (nonatomic, readonly) UILabel *label;
@end
@implementation BKIOSSidebarHeading
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _label = [UILabel new];
    _label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    _label.adjustsFontForContentSizeCategory = YES;
    _label.textColor = UIColor.secondaryLabelColor;
    _label.accessibilityTraits = UIAccessibilityTraitHeader;
    _label.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_label];
    [NSLayoutConstraint activateConstraints:@[
        [_label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:6.0],
        [_label.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor],
        [_label.topAnchor constraintEqualToAnchor:self.topAnchor constant:8.0],
        [_label.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-8.0],
    ]];
    return self;
}
@end

@interface BKIOSSidebarVC : UIViewController <UICollectionViewDelegate, UICollectionViewDragDelegate, UICollectionViewDropDelegate>
@property (nonatomic, weak) BKIOSCanvasView *canvas;
@property (nonatomic, readonly) UICollectionView *list;
@property (nonatomic, readonly) BOOL shown;
- (void)syncConfig:(const BkMacSidebarConfig *)cfg items:(const BkMacSidebarItem *)items count:(size_t)count
              menu:(const BkContextMenuItem *)menu menuCount:(size_t)menuCount strings:(const uint8_t *)strings length:(size_t)length;
- (void)poll:(BkMacSidebarPoll *)out;
@end

@implementation BKIOSSidebarVC {
    UIVisualEffectView *_glass;
    UICollectionViewDiffableDataSource<NSNumber *, NSNumber *> *_source;
    UIButton *_footer;
    UIView *_line;
    NSLayoutConstraint *_listBottom;

    NSMutableArray<BKIOSSidebarNode *> *_cards;
    NSMutableArray<BKIOSSidebarNode *> *_roots;
    NSDictionary<NSNumber *, BKIOSSidebarNode *> *_byId;
    NSMutableDictionary<NSNumber *, UIImage *> *_pictures;
    uint32_t _picturesVersion;
    NSData *_last, *_strings;
    NSString *_pinTitle, *_unpinLabel;
    BOOL _cardsOn, _movesOn;

    uint32_t _selected, _appSelected, _picked, _toggled, _footerId;
    BOOL _toggledOpen, _footerTapped;
    NSMutableArray<NSArray<NSNumber *> *> *_moves;

    BKIOSSidebarNode *_dragged, *_homeParent, *_slotNode, *_into;
    UIDragItem *_dragItem;
    NSUInteger _homeIndex;
    NSInteger _homeCard, _cardSlot; // -1 for none
    BOOL _slotShown, _inGrid, _asCard;
    BKIOSSidebarSlotView *_ring;
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    _cards = [NSMutableArray array];
    _roots = [NSMutableArray array];
    _moves = [NSMutableArray array];
    _pictures = [NSMutableDictionary dictionary];
    _slotNode = [BKIOSSidebarNode new];
    _slotNode.kind = BK_MSBL_ITEM_SLOT;
    _homeCard = _cardSlot = -1;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    UIView *view = self.view;
    view.backgroundColor = UIColor.clearColor;
    UIVisualEffect *effect = nil;
    if (@available(iOS 26.0, *)) effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
    _glass = [[UIVisualEffectView alloc] initWithEffect:effect ?: [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterial]];
    _glass.clipsToBounds = YES;
    [view addSubview:_glass];

    __weak typeof(self) weakSelf = self;
    UICollectionViewCompositionalLayout *layout = [[UICollectionViewCompositionalLayout alloc]
        initWithSectionProvider:^NSCollectionLayoutSection *(NSInteger section, id<NSCollectionLayoutEnvironment> env) {
            return [weakSelf layoutOfSection:section in:env];
        }];
    _list = [[UICollectionView alloc] initWithFrame:view.bounds collectionViewLayout:layout];
    _list.backgroundColor = UIColor.clearColor;
    _list.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _list.alwaysBounceVertical = YES;
    _list.delegate = self;
    _list.dragDelegate = self;
    _list.dropDelegate = self;
    _list.springLoaded = YES;
    _list.selectionFollowsFocus = NO;
    _list.scrollsToTop = NO; // a tap on the status bar is the page's
    [_glass.contentView addSubview:_list];
    [self makeSource];

    _line = [UIView new];
    _line.backgroundColor = UIColor.separatorColor;
    _line.hidden = YES;
    [_glass.contentView addSubview:_line];
    UIButtonConfiguration *plain = [UIButtonConfiguration plainButtonConfiguration];
    plain.imagePadding = 8.0;
    plain.titleLineBreakMode = NSLineBreakByTruncatingTail;
    _footer = [UIButton buttonWithConfiguration:plain primaryAction:nil];
    _footer.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    _footer.hidden = YES;
    _footer.pointerInteractionEnabled = YES;
    [_footer addTarget:self action:@selector(footerWasTapped) forControlEvents:UIControlEventTouchUpInside];
    [_glass.contentView addSubview:_footer];
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withHandler:^(__kindof id<UITraitEnvironment> env, UITraitCollection *was) {
        (void)was;
        BKIOSSidebarVC *s = (BKIOSSidebarVC *)env;
        [s.list.collectionViewLayout invalidateLayout];
        [s.view setNeedsLayout];
    }];
}

- (void)viewSafeAreaInsetsDidChange { [super viewSafeAreaInsetsDidChange]; [self.view setNeedsLayout]; }

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *view = self.view;
    UIEdgeInsets safe = view.safeAreaInsets;
    CGFloat edge = 0.0, radius = 0.0;
    if (@available(iOS 26.0, *)) {
        // Below the buttons of a window, too
        safe = [view edgeInsetsForLayoutRegion:[UIViewLayoutRegion safeAreaLayoutRegionWithCornerAdaptation:UIViewLayoutRegionAdaptivityAxisVertical]];
        edge = 8.0;
        radius = 26.0;
    }
    CGRect r = view.bounds;
    BOOL rtl = view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat outer = rtl ? safe.right : safe.left;
    CGRect panel = CGRectMake(rtl ? 0.0 : outer + edge, edge, r.size.width - outer - edge, r.size.height - 2.0 * edge);
    if (!CGRectEqualToRect(_glass.frame, panel)) _glass.frame = panel;
    _glass.layer.cornerRadius = radius;
    _glass.layer.cornerCurve = kCACornerCurveContinuous;
    CGFloat bottom = fmax(0.0, safe.bottom - edge), foot = _footer.hidden ? 0.0 : fmax(50.0, _footer.intrinsicContentSize.height + 8.0);
    CGFloat top = fmax(12.0, safe.top - edge + 4.0), listH = panel.size.height - (foot > 0.0 ? foot + bottom : 0.0);
    _list.frame = CGRectMake(0.0, 0.0, panel.size.width, listH);
    UIEdgeInsets in = UIEdgeInsetsMake(top, 0.0, foot > 0.0 ? 8.0 : bottom + 8.0, 0.0);
    if (!UIEdgeInsetsEqualToEdgeInsets(_list.contentInset, in)) {
        BOOL atTop = _list.contentOffset.y <= -_list.contentInset.top + 0.5;
        _list.contentInset = in;
        _list.verticalScrollIndicatorInsets = in;
        if (atTop) _list.contentOffset = CGPointMake(0.0, -top);
    }
    _line.frame = CGRectMake(16.0, listH, panel.size.width - 32.0, 1.0 / fmax(1.0, view.traitCollection.displayScale));
    _footer.frame = CGRectMake(8.0, listH, panel.size.width - 16.0, foot);
}

// --- Layout and cells ---

- (CGFloat)cardHeight {
    UITraitCollection *t = self.traitCollection;
    CGFloat two = 2.0 * 13.0 + bk_sidebar_count_font(YES, t).lineHeight + 2.0 * bk_sidebar_name_font(YES, t).lineHeight + 2.0;
    return ceil(fmax(two, [UIFontMetrics.defaultMetrics scaledValueForValue:82.0 compatibleWithTraitCollection:t]));
}
/// Two in a row. At the largest text sizes a name needs the whole width.
- (NSInteger)columns { return UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory) ? 1 : 2; }

- (NSCollectionLayoutSection *)layoutOfSection:(NSInteger)section in:(id<NSCollectionLayoutEnvironment>)env {
    if (section == 0) {
        NSCollectionLayoutSize *size = [NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1.0]
                                                                     heightDimension:[NSCollectionLayoutDimension absoluteDimension:[self cardHeight]]];
        // A repeated item keeps its own width, so that has to be the column's
        NSInteger columns = [self columns];
        CGFloat wide = fmax(1.0, floor((env.container.effectiveContentSize.width - 2.0 * BKSidebarInset - BKSidebarGap * (CGFloat)(columns - 1)) / (CGFloat)columns));
        NSCollectionLayoutItem *item = [NSCollectionLayoutItem itemWithLayoutSize:[NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension absoluteDimension:wide]
                                                                                                               heightDimension:size.heightDimension]];
        NSCollectionLayoutGroup *group = [NSCollectionLayoutGroup horizontalGroupWithLayoutSize:size repeatingSubitem:item count:columns];
        group.interItemSpacing = [NSCollectionLayoutSpacing fixedSpacing:BKSidebarGap];
        NSCollectionLayoutSection *s = [NSCollectionLayoutSection sectionWithGroup:group];
        s.interGroupSpacing = BKSidebarGap;
        BOOL any = [_source.snapshot numberOfItemsInSection:@0] > 0;
        s.contentInsets = any ? NSDirectionalEdgeInsetsMake(0.0, BKSidebarInset, 10.0, BKSidebarInset) : NSDirectionalEdgeInsetsZero;
        if (any && _pinTitle.length > 0u) {
            NSCollectionLayoutSize *head = [NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1.0]
                                                                         heightDimension:[NSCollectionLayoutDimension estimatedDimension:36.0]];
            s.boundarySupplementaryItems = @[[NSCollectionLayoutBoundarySupplementaryItem boundarySupplementaryItemWithLayoutSize:head
                elementKind:UICollectionElementKindSectionHeader alignment:NSRectAlignmentTop]];
        }
        return s;
    }
    UICollectionLayoutListConfiguration *c = [[UICollectionLayoutListConfiguration alloc] initWithAppearance:UICollectionLayoutListAppearanceSidebar];
    c.backgroundColor = UIColor.clearColor;
    c.showsSeparators = NO;
    NSCollectionLayoutSection *s = [NSCollectionLayoutSection sectionWithListConfiguration:c layoutEnvironment:env];
    s.contentInsets = NSDirectionalEdgeInsetsMake(0.0, BKSidebarInset, 8.0, BKSidebarInset);
    return s;
}

- (BKIOSSidebarNode *)nodeOf:(NSNumber *)item {
    uint64_t v = item.unsignedLongLongValue;
    return v == BKSidebarRowSlot || v == BKSidebarCardSlot ? _slotNode : _byId[@((uint32_t)v)];
}

- (void)makeSource {
    __weak typeof(self) weakSelf = self;
    UICollectionViewCellRegistration *card = [UICollectionViewCellRegistration registrationWithCellClass:BKIOSSidebarCardCell.class
        configurationHandler:^(__kindof UICollectionViewCell *cell, NSIndexPath *path, NSNumber *item) {
            (void)path;
            BKIOSSidebarNode *n = [weakSelf nodeOf:item];
            ((BKIOSSidebarCardCell *)cell).picture = [weakSelf pictureOf:n];
            ((BKIOSSidebarCardCell *)cell).node = n;
        }];
    UICollectionViewCellRegistration *row = [UICollectionViewCellRegistration registrationWithCellClass:BKIOSSidebarRowCell.class
        configurationHandler:^(__kindof UICollectionViewCell *cell, NSIndexPath *path, NSNumber *item) {
            (void)path;
            [weakSelf fillRow:cell with:[weakSelf nodeOf:item]];
        }];
    UICollectionViewCellRegistration *slot = [UICollectionViewCellRegistration registrationWithCellClass:BKIOSSidebarSlotCell.class
        configurationHandler:^(__kindof UICollectionViewCell *cell, NSIndexPath *path, NSNumber *item) {
            (void)path;
            [weakSelf fillSlot:((BKIOSSidebarSlotCell *)cell).slot card:item.unsignedLongLongValue == BKSidebarCardSlot];
        }];
    _source = [[UICollectionViewDiffableDataSource alloc] initWithCollectionView:_list
        cellProvider:^UICollectionViewCell *(UICollectionView *cv, NSIndexPath *path, NSNumber *item) {
            uint64_t v = item.unsignedLongLongValue;
            UICollectionViewCellRegistration *r = v == BKSidebarRowSlot || v == BKSidebarCardSlot ? slot : v >= BKSidebarCardBit ? card : row;
            return [cv dequeueConfiguredReusableCellWithRegistration:r forIndexPath:path item:item];
        }];
    UICollectionViewSupplementaryRegistration *head = [UICollectionViewSupplementaryRegistration registrationWithSupplementaryClass:BKIOSSidebarHeading.class
        elementKind:UICollectionElementKindSectionHeader configurationHandler:^(__kindof UICollectionReusableView *v, NSString *kind, NSIndexPath *path) {
            (void)kind; (void)path;
            BKIOSSidebarVC *s = weakSelf;
            ((BKIOSSidebarHeading *)v).label.text = s ? s->_pinTitle : nil;
        }];
    _source.supplementaryViewProvider = ^UICollectionReusableView *(UICollectionView *cv, NSString *kind, NSIndexPath *path) {
        (void)kind;
        return [cv dequeueConfiguredReusableSupplementaryViewWithRegistration:head forIndexPath:path];
    };
}

- (UIImage *)pictureOf:(BKIOSSidebarNode *)n {
    if (n.imageTex == 0u) return nil;
    BkWindowSlot *slot = bk_slot_get(self.canvas.bkHandle);
    if (!slot || !slot->metal) return nil;
    uint32_t version = bk_metal_texture_version(slot->metal);
    if (version != _picturesVersion) {
        _picturesVersion = version;
        [_pictures removeAllObjects];
    }
    UIImage *img = _pictures[@(n.imageTex)];
    if (img) return img;
    CGImageRef cg = bk_metal_texture_copy_cgimage(slot->metal, n.imageTex, 128u);
    if (!cg) return nil;
    CGRect r = CGRectMake(0.0, 0.0, 26.0, 26.0);
    img = [[[UIGraphicsImageRenderer alloc] initWithSize:r.size] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        (void)ctx;
        [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:6.0] addClip];
        [[UIImage imageWithCGImage:cg] drawInRect:r];
    }];
    img = [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    CGImageRelease(cg);
    _pictures[@(n.imageTex)] = img;
    return img;
}

- (NSInteger)levelOf:(BKIOSSidebarNode *)n {
    NSInteger level = 0;
    for (BKIOSSidebarNode *p = n.parent; p; p = p.parent) if (bk_sidebar_is_folder(p)) level++;
    return level;
}

- (void)fillRow:(BKIOSSidebarRowCell *)cell with:(BKIOSSidebarNode *)n {
    BOOL section = n.kind == BK_MSBL_ITEM_SECTION, works = !section && bk_sidebar_works(n), disabled = (n.flags & BK_MSBL_IFLAG_DISABLED) != 0u;
    UIListContentConfiguration *c = section ? UIListContentConfiguration.sidebarHeaderConfiguration : UIListContentConfiguration.sidebarCellConfiguration;
    c.text = n.label;
    if (!section) {
        UIImage *picture = [self pictureOf:n];
        c.image = works ? BKIOSSidebarRowCell.room : picture ?: [UIImage systemImageNamed:n.symbol];
        if (n.tint && !picture) c.imageProperties.tintColor = n.tint;
        // In the column that symbols have
        if (works) c.imageProperties.reservedLayoutSize = CGSizeMake(UIListContentImageStandardDimension, UIListContentImageStandardDimension);
        c.textProperties.numberOfLines = 2;
        if (disabled) c.textProperties.color = UIColor.tertiaryLabelColor;
    }
    cell.contentConfiguration = c;
    [cell showWorking:works];
    cell.indentationLevel = [self levelOf:n];
    NSMutableArray<UICellAccessory *> *extra = [NSMutableArray array];
    if (n.badge.length > 0u) {
        UICellAccessoryLabel *l = [[UICellAccessoryLabel alloc] initWithText:n.badge];
        l.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        l.adjustsFontForContentSizeCategory = YES;
        [extra addObject:l];
    }
    if ((n.flags & BK_MSBL_IFLAG_COLLAPSIBLE) != 0u && (section || n.children.count > 0u)) {
        __weak typeof(self) weakSelf = self;
        uint32_t itemId = n.itemId;
        UIButton *chevron = [UIButton buttonWithType:UIButtonTypeSystem primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
            (void)a;
            BKIOSSidebarVC *s = weakSelf;
            if (s) [s toggle:s->_byId[@(itemId)]];
        }]];
        UIImageSymbolConfiguration *small = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleFootnote scale:UIImageSymbolScaleMedium];
        [chevron setImage:[UIImage systemImageNamed:n.expanded ? @"chevron.down" : @"chevron.forward" withConfiguration:[small configurationByApplyingConfiguration:
            [UIImageSymbolConfiguration configurationWithWeight:UIImageSymbolWeightSemibold]]] forState:UIControlStateNormal];
        chevron.accessibilityLabel = n.label;
        if (@available(iOS 18.0, *)) chevron.accessibilityExpandedStatus = n.expanded ? UIAccessibilityExpandedStatusExpanded : UIAccessibilityExpandedStatusCollapsed;
        chevron.bounds = CGRectMake(0.0, 0.0, 32.0, 36.0);
        [extra addObject:[[UICellAccessoryCustomView alloc] initWithCustomView:chevron placement:UICellAccessoryPlacementTrailing]];
    }
    cell.accessories = extra;
}

- (void)fillSlot:(BKIOSSidebarSlotView *)slot card:(BOOL)card {
    slot.radius = card ? BKSidebarCardRadius : BKSidebarRowRadius;
    slot.caption = card ? nil : _slotNode.label;
    slot.look = (card ? _cardSlot < 0 : _slotNode.label.length > 0u) ? BKIOSSlotHint : BKIOSSlotGap;
}

// --- What is shown ---

- (void)addRows:(NSArray<BKIOSSidebarNode *> *)list to:(NSMutableArray<NSNumber *> *)out {
    for (BKIOSSidebarNode *n in list) {
        [out addObject:n == _slotNode ? @(BKSidebarRowSlot) : @(n.itemId)];
        BOOL section = n.kind == BK_MSBL_ITEM_SECTION;
        if (n.expanded || (section && (n.flags & BK_MSBL_IFLAG_COLLAPSIBLE) == 0u)) [self addRows:n.children to:out];
    }
}

- (void)show:(BOOL)animated {
    NSMutableArray<NSNumber *> *cards = [NSMutableArray array], *rows = [NSMutableArray array];
    for (BKIOSSidebarNode *n in _cards) if (n != _dragged) [cards addObject:@(n.itemId | BKSidebarCardBit)];
    // A first card needs a place to go to
    if (_cardSlot >= 0) [cards insertObject:@(BKSidebarCardSlot) atIndex:MIN((NSUInteger)_cardSlot, cards.count)];
    else if (_dragged && _cardsOn && cards.count == 0u) [cards addObject:@(BKSidebarCardSlot)];
    [self addRows:_roots to:rows];
    NSDiffableDataSourceSnapshot<NSNumber *, NSNumber *> *was = _source.snapshot, *s = [NSDiffableDataSourceSnapshot new];
    [s appendSectionsWithIdentifiers:@[@0, @1]];
    [s appendItemsWithIdentifiers:cards intoSectionWithIdentifier:@0];
    [s appendItemsWithIdentifiers:rows intoSectionWithIdentifier:@1];
    NSMutableArray<NSNumber *> *same = [NSMutableArray array];
    NSSet *old = [NSSet setWithArray:was.itemIdentifiers];
    for (NSNumber *i in s.itemIdentifiers) if ([old containsObject:i]) [same addObject:i];
    [s reconfigureItemsWithIdentifiers:same];
    BOOL heading = was.numberOfSections > 0 && ([was numberOfItemsInSection:@0] > 0) != (cards.count > 0u);
    [_source applySnapshot:s animatingDifferences:animated && _list.window && !bk_reduce_motion_enabled()];
    if (heading) [_list.collectionViewLayout invalidateLayout];
    [self showSelection];
}

- (void)showSelection {
    NSIndexPath *want = _selected == 0u ? nil : [_source indexPathForItemIdentifier:@(_selected | BKSidebarCardBit)] ?: [_source indexPathForItemIdentifier:@(_selected)];
    for (NSIndexPath *p in _list.indexPathsForSelectedItems) if (![p isEqual:want]) [_list deselectItemAtIndexPath:p animated:NO];
    if (want && ![_list.indexPathsForSelectedItems containsObject:want]) [_list selectItemAtIndexPath:want animated:NO scrollPosition:UICollectionViewScrollPositionNone];
}

- (BOOL)shown { return self.isViewLoaded && !self.view.hidden; }

/// A grid moves only where it is seen: not in a cell that waits to be used again, nor in a sidebar that is away.
static void bk_sidebar_rest(UICollectionViewCell *cell, BOOL rests) {
    BKIOSPulseGridView *p = [cell isKindOfClass:BKIOSSidebarCardCell.class] ? ((BKIOSSidebarCardCell *)cell).plate.pulse
        : [cell isKindOfClass:BKIOSSidebarRowCell.class] ? ((BKIOSSidebarRowCell *)cell).pulse : nil;
    p.bkOccluded = rests;
}
- (void)collectionView:(UICollectionView *)cv willDisplayCell:(UICollectionViewCell *)cell forItemAtIndexPath:(NSIndexPath *)path {
    (void)cv; (void)path;
    bk_sidebar_rest(cell, self.view.hidden);
}
- (void)collectionView:(UICollectionView *)cv didEndDisplayingCell:(UICollectionViewCell *)cell forItemAtIndexPath:(NSIndexPath *)path {
    (void)cv; (void)path;
    bk_sidebar_rest(cell, YES);
}
- (void)showSidebar:(BOOL)shows {
    if (self.view.hidden == !shows) return;
    self.view.hidden = !shows;
    for (UICollectionViewCell *c in _list.visibleCells) bk_sidebar_rest(c, !shows);
}

- (void)syncConfig:(const BkMacSidebarConfig *)cfg items:(const BkMacSidebarItem *)items count:(size_t)count
              menu:(const BkContextMenuItem *)menu menuCount:(size_t)menuCount strings:(const uint8_t *)strings length:(size_t)length {
    if ((cfg->flags & BK_MSBL_ENABLED) == 0u) {
        [self endMove];
        _last = nil;
        [self showSidebar:NO];
        return;
    }
    [self loadViewIfNeeded];
    BOOL first = self.view.hidden || !_last;
    [self showSidebar:YES];
    // While a row is dragged, and until the app has heard where it went, its rows are older than what is seen here
    if (_dragged || _moves.count > 0u) return;
    NSMutableData *all = [NSMutableData dataWithBytes:cfg length:sizeof(*cfg)];
    if (count > 0u) [all appendBytes:items length:count * sizeof(*items)];
    if (menuCount > 0u) [all appendBytes:menu length:menuCount * sizeof(*menu)];
    if (length > 0u) [all appendBytes:strings length:length];
    if ([all isEqualToData:_last]) return;
    _last = all;
    _strings = [NSData dataWithBytes:strings length:length];

    UIUserInterfaceStyle style = (cfg->flags & BK_MSBL_LIGHT_MODE) != 0u ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    if (self.overrideUserInterfaceStyle != style) self.overrideUserInterfaceStyle = style;
    _cardsOn = (cfg->flags & BK_MSBL_CARDS) != 0u;
    _movesOn = (cfg->flags & BK_MSBL_MOVES) != 0u;
    _list.dragInteractionEnabled = _movesOn;
    _pinTitle = bk_hosted_str(strings, length, cfg->pin_title_off, cfg->pin_title_len);
    _unpinLabel = bk_hosted_str(strings, length, cfg->unpin_off, cfg->unpin_len);
    _footerId = cfg->footer_id;
    _footer.hidden = _line.hidden = _footerId == 0u;
    if (_footerId != 0u) {
        UIButtonConfiguration *b = _footer.configuration;
        b.title = bk_hosted_str(strings, length, cfg->footer_label_off, cfg->footer_label_len);
        b.image = [UIImage systemImageNamed:bk_hosted_str(strings, length, cfg->footer_symbol_off, cfg->footer_symbol_len)];
        _footer.configuration = b;
    }
    [self.view setNeedsLayout];

    NSMutableArray<BKIOSSidebarNode *> *nodes = [NSMutableArray arrayWithCapacity:count];
    NSMutableDictionary<NSNumber *, BKIOSSidebarNode *> *byId = [NSMutableDictionary dictionaryWithCapacity:count];
    for (size_t i = 0u; i < count; i++) {
        const BkMacSidebarItem *d = &items[i];
        if (byId[@(d->item_id)]) continue; // an id twice would be the end of the data source
        BKIOSSidebarNode *was = _byId[@(d->item_id)], *n = was ?: [BKIOSSidebarNode new];
        BOOL section = d->kind == BK_MSBL_ITEM_SECTION, open = (d->flags & BK_MSBL_IFLAG_EXPANDED) != 0u;
        n.itemId = d->item_id;
        n.parentId = d->parent_id;
        n.kind = d->kind;
        n.flags = d->flags;
        n.label = bk_hosted_str(strings, length, d->label_off, d->label_len);
        n.symbol = bk_hosted_str(strings, length, d->symbol_off, d->symbol_len);
        n.badge = bk_hosted_str(strings, length, d->badge_off, d->badge_len);
        n.tint = (d->flags & BK_MSBL_IFLAG_HAS_TINT) != 0u ? [UIColor colorWithRed:d->tint_r green:d->tint_g blue:d->tint_b alpha:d->tint_a] : nil;
        n.imageTex = d->image_tex;
        n.menu = d->menu_count > 0u && (size_t)d->menu_off + d->menu_count <= menuCount
            ? [NSData dataWithBytes:menu + d->menu_off length:d->menu_count * sizeof(BkContextMenuItem)] : nil;
        // A heading is the person's to close. A folder is the app's, but not with an answer from before the person's tap
        if (!was || (!section && n.appExpanded != open && _toggled != n.itemId)) n.expanded = open;
        n.appExpanded = open;
        byId[@(n.itemId)] = n;
        [nodes addObject:n];
    }
    _byId = byId;
    NSMutableArray<BKIOSSidebarNode *> *cards = [NSMutableArray array];
    _roots = bk_sidebar_link(nodes, _cardsOn ? cards : nil);
    _cards = cards;
    uint32_t selected = (cfg->flags & BK_MSBL_HAS_SELECTION) != 0u ? cfg->selected_id : 0u;
    // A tap the app has not heard of yet is newer than its answer
    if (_picked == 0u && (first || selected != _appSelected || (cfg->flags & BK_MSBL_FORCE_SELECTION) != 0u)) _selected = selected;
    _appSelected = selected;
    [self show:!first];
}

- (void)wake {
    _last = nil;
    BkWindowSlot *slot = bk_slot_get(self.canvas.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_WAKE;
    bk_slot_push_event(slot, ev);
    [self.canvas requestDisplayLinkWake:YES];
}

- (void)poll:(BkMacSidebarPoll *)out {
    memset(out, 0, sizeof(*out));
    if (!self.shown) return;
    out->flags = BK_MSBL_POLL_ACTIVE;
    if (_picked != 0u) {
        out->flags |= BK_MSBL_POLL_SELECTED;
        out->selected_id = _picked;
        _picked = 0u;
    }
    if (_toggled != 0u) {
        out->flags |= BK_MSBL_POLL_TOGGLED;
        out->toggled_id = _toggled;
        out->toggled_expanded = _toggledOpen ? 1u : 0u;
        _toggled = 0u;
    }
    if (_footerTapped) {
        out->flags |= BK_MSBL_POLL_FOOTER;
        _footerTapped = NO;
    }
    NSArray<NSNumber *> *m = _moves.firstObject;
    if (m) {
        out->flags |= BK_MSBL_POLL_MOVED;
        out->moved_id = m[0].unsignedIntValue;
        out->move_kind = m[1].unsignedIntValue;
        out->move_target_id = m[2].unsignedIntValue;
        out->move_index = m[3].unsignedIntValue;
        [_moves removeObjectAtIndex:0u];
        if (_moves.count > 0u) [self wake];
    }
}

// --- Taps ---

- (void)footerWasTapped {
    _footerTapped = YES;
    [self wake];
}

- (void)toggle:(BKIOSSidebarNode *)n {
    if (!n) return;
    n.expanded = !n.expanded;
    if (bk_sidebar_is_folder(n)) {
        _toggled = n.itemId;
        _toggledOpen = n.expanded;
        [self wake];
    }
    [self show:YES];
}

- (BOOL)collectionView:(UICollectionView *)cv shouldSelectItemAtIndexPath:(NSIndexPath *)path {
    BKIOSSidebarNode *n = [self nodeOf:[_source itemIdentifierForIndexPath:path]];
    if (n.kind == BK_MSBL_ITEM_SECTION && !cv.hasActiveDrag && (n.flags & BK_MSBL_IFLAG_COLLAPSIBLE) != 0u) [self toggle:n];
    return bk_sidebar_is_row(n) && (n.flags & BK_MSBL_IFLAG_DISABLED) == 0u;
}
- (BOOL)collectionView:(UICollectionView *)cv shouldHighlightItemAtIndexPath:(NSIndexPath *)path {
    (void)cv;
    return [self nodeOf:[_source itemIdentifierForIndexPath:path]] != _slotNode;
}

- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)path {
    (void)cv;
    BKIOSSidebarNode *n = [self nodeOf:[_source itemIdentifierForIndexPath:path]];
    if (_dragged) {
        // A row held over a closed folder opens it, and the page stays
        if (bk_sidebar_is_folder(n) && !n.expanded) [self toggle:n];
        [self showSelection];
        return;
    }
    // Also when it is selected already: the page goes back to its start then, as with a tab
    _selected = _picked = n.itemId;
    [self showSelection];
    [self wake];
}

- (BOOL)collectionView:(UICollectionView *)cv shouldSpringLoadItemAtIndexPath:(NSIndexPath *)path withContext:(id<UISpringLoadedInteractionContext>)context {
    (void)cv; (void)context;
    BKIOSSidebarNode *n = [self nodeOf:[_source itemIdentifierForIndexPath:path]];
    if (_dragged) return bk_sidebar_is_folder(n) && n.children.count > 0u && !n.expanded;
    return bk_sidebar_is_row(n) && n.itemId != _selected;
}

- (UIContextMenuConfiguration *)collectionView:(UICollectionView *)cv contextMenuConfigurationForItemsAtIndexPaths:(NSArray<NSIndexPath *> *)paths point:(CGPoint)point {
    (void)cv; (void)point;
    BKIOSSidebarNode *n = paths.count == 1u ? [self nodeOf:[_source itemIdentifierForIndexPath:paths[0]]] : nil;
    NSData *items = n.menu, *strings = _strings;
    if (items.length == 0u) return nil;
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        (void)suggested;
        size_t at = 0u;
        return bk_build_uimenu_range(items.bytes, items.length / sizeof(BkContextMenuItem), &at, @"", nil, strings.bytes, strings.length, ^(uint32_t itemId) {
            BKIOSCanvasView *canvas = weakSelf.canvas;
            BkWindowSlot *slot = canvas ? bk_slot_get(canvas.bkHandle) : NULL;
            if (!slot) return;
            BkEvent ev = {0};
            ev.kind = BK_EV_MENU_ACTION;
            ev.a = itemId;
            ev.timestamp_s = CACurrentMediaTime();
            bk_slot_push_event(slot, ev);
            [canvas requestDisplayLinkWake:YES];
        });
    }];
}

// --- Dragging. See appkit/sidebar_drag.inc, which does the same on the Mac ---

- (BOOL)canDrag:(BKIOSSidebarNode *)n {
    return _movesOn && !_dragged && bk_sidebar_is_row(n) && (n.flags & BK_MSBL_IFLAG_DRAGGABLE) != 0u && (n.flags & BK_MSBL_IFLAG_DISABLED) == 0u;
}
- (NSMutableArray<BKIOSSidebarNode *> *)listOf:(BKIOSSidebarNode *)parent { return parent ? parent.children : _roots; }

- (void)takeSlotOut {
    if (_slotShown) [[self listOf:_slotNode.parent] removeObjectIdenticalTo:_slotNode];
    _slotShown = NO;
    _slotNode.parent = nil;
    _slotNode.label = nil;
}

/// The slot goes to `index` of `parent`, counted without it. YES when that is a change.
- (BOOL)putSlotIn:(BKIOSSidebarNode *)parent at:(NSUInteger)index caption:(NSString *)caption {
    NSMutableArray *list = [self listOf:parent];
    BOOL same = _slotShown && _slotNode.parent == parent && [list indexOfObjectIdenticalTo:_slotNode] == index && (caption == _slotNode.label || [caption isEqualToString:_slotNode.label]);
    if (same) return NO;
    [self takeSlotOut];
    [list insertObject:_slotNode atIndex:MIN(index, list.count)];
    _slotNode.parent = parent;
    _slotNode.label = caption;
    _slotShown = YES;
    parent.expanded = YES;
    return YES;
}

- (void)putRingOn:(BKIOSSidebarNode *)n {
    if (_into == n) return;
    _into = n;
    [_ring removeFromSuperview];
    _ring = nil;
    NSIndexPath *path = n ? [_source indexPathForItemIdentifier:@(n.itemId)] : nil, *gap = _slotShown ? [_source indexPathForItemIdentifier:@(BKSidebarRowSlot)] : nil;
    UICollectionViewCell *cell = path ? [_list cellForItemAtIndexPath:path] : nil;
    if (cell) {
        _ring = [[BKIOSSidebarSlotView alloc] initWithFrame:cell.bounds];
        _ring.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _ring.look = BKIOSSlotRing;
        [cell addSubview:_ring];
    }
    // The gap stays, or the row under the finger would move away
    if (gap) [_list cellForItemAtIndexPath:gap].contentView.alpha = n ? 0.35 : 1.0;
}

/// Under the first heading, or at the end, while the list has no rows. YES when something changes.
- (BOOL)hintIfListIsEmpty {
    if (bk_sidebar_count_rows(_roots) > 0u) {
        BOOL was = _slotShown;
        [self takeSlotOut];
        return was;
    }
    BKIOSSidebarNode *under = nil;
    for (BKIOSSidebarNode *n in _roots) if (n.kind == BK_MSBL_ITEM_SECTION && !bk_sidebar_is_pinned(n)) { under = n; break; }
    NSUInteger end = _roots.count - (_slotShown && !_slotNode.parent ? 1u : 0u);
    return [self putSlotIn:under at:under ? 0u : end caption:_unpinLabel];
}

- (void)beginMoveOf:(BKIOSSidebarNode *)n item:(UIDragItem *)item {
    if (![self canDrag:n]) return;
    _dragged = n;
    _dragItem = item;
    NSUInteger card = _cardsOn ? [_cards indexOfObjectIdenticalTo:n] : NSNotFound;
    _homeCard = card == NSNotFound ? -1 : (NSInteger)card;
    _homeParent = n.parent;
    _homeIndex = 0u;
    _asCard = _inGrid = _homeCard >= 0;
    if (_inGrid) {
        _cardSlot = _homeCard;
        [self hintIfListIsEmpty];
    } else {
        NSMutableArray *list = [self listOf:_homeParent];
        _homeIndex = [list indexOfObjectIdenticalTo:n];
        if (_homeIndex != NSNotFound) [list removeObjectAtIndex:_homeIndex];
        else _homeIndex = list.count;
        [self putSlotIn:_homeParent at:_homeIndex caption:nil];
    }
    [self show:YES];
}

- (BkSidebarMove)moveIn:(BKIOSSidebarNode *)parent at:(NSUInteger)index {
    NSMutableArray *list = _slotShown ? [self listOf:_slotNode.parent] : nil;
    NSUInteger was = list ? [list indexOfObjectIdenticalTo:_slotNode] : NSNotFound;
    if (was != NSNotFound) [list removeObjectAtIndex:was];
    BkSidebarMove m = bk_sidebar_move_to(_dragged, _roots, parent, index);
    if (was != NSNotFound) [list insertObject:_slotNode atIndex:was];
    return m;
}

- (void)goToList:(BKIOSSidebarNode *)parent at:(NSUInteger)index {
    BkSidebarMove m = [self moveIn:parent at:index];
    if (m.kind == BK_MSBL_MOVE_NONE) return;
    [self putRingOn:nil];
    BOOL changed = _cardSlot >= 0;
    _inGrid = NO;
    _cardSlot = -1;
    changed |= [self putSlotIn:parent at:index caption:_cardsOn && m.kind == BK_MSBL_MOVE_UNPIN ? _unpinLabel : nil];
    if (changed) [self show:YES];
    [self showPictureAsCard:NO];
}

- (NSUInteger)indexWithoutSlot:(BKIOSSidebarNode *)n {
    NSArray *list = [self listOf:n.parent];
    NSUInteger at = [list indexOfObjectIdenticalTo:n];
    if (_slotShown && _slotNode.parent == n.parent && [list indexOfObjectIdenticalTo:_slotNode] < at) at--;
    return at;
}
- (NSUInteger)countWithoutSlot:(BKIOSSidebarNode *)parent { return [self listOf:parent].count - (_slotShown && _slotNode.parent == parent ? 1u : 0u); }

/// Whether `v` has passed `edge`. A finger is never quite still, so from where the row is already it takes some points more to
/// leave: `is` says on which side of the edge that is, 1 past it, -1 before it, and 0 for neither.
static BOOL bk_sidebar_past(CGFloat v, CGFloat edge, int is) { return v >= edge - (CGFloat)is * BK_DRAG_HYSTERESIS; }

/// The place among the cards at `p`, -1 below them. The places stand still while the cards move.
- (NSInteger)placeAt:(CGPoint)p {
    NSInteger shown = [_source.snapshot numberOfItemsInSection:@0];
    if (shown == 0) return -1;
    CGRect first = [_list.collectionViewLayout layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]].frame;
    CGRect last = [_list.collectionViewLayout layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:shown - 1 inSection:0]].frame;
    BOOL here = _inGrid && _cardSlot >= 0;
    if (bk_sidebar_past(p.y, CGRectGetMaxY(last) + BKSidebarGap, here ? -1 : 0)) return -1;
    NSInteger columns = [self columns];
    CGFloat step = first.size.height + BKSidebarGap, mid = CGRectGetMidX(_list.bounds);
    BOOL rtl = _list.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    NSInteger most = (NSInteger)_cards.count - ([_cards containsObject:_dragged] ? 1 : 0);
    if (here && _cardSlot <= most) {
        // Around the place that the row has now
        CGFloat top = first.origin.y - BKSidebarGap * 0.5 + (CGFloat)(_cardSlot / columns) * step;
        BOOL right = (_cardSlot % columns == 1) != rtl;
        BOOL beside = columns == 1 || (right ? p.x > mid - BK_DRAG_HYSTERESIS : p.x < mid + BK_DRAG_HYSTERESIS);
        if (beside && p.y > top - BK_DRAG_HYSTERESIS && p.y < top + step + BK_DRAG_HYSTERESIS) return _cardSlot;
    }
    NSInteger row = MAX(0, (NSInteger)floor((p.y - first.origin.y + BKSidebarGap * 0.5) / step));
    BOOL second = columns == 2 && (p.x > mid) != rtl;
    return MIN(most, row * columns + (second ? 1 : 0));
}

- (void)followTo:(CGPoint)p {
    NSInteger place = _cardsOn ? [self placeAt:p] : -1;
    if (place >= 0) {
        [self putRingOn:nil];
        BOOL changed = _cardSlot != place;
        _inGrid = YES;
        _cardSlot = place;
        changed |= [self hintIfListIsEmpty];
        if (changed) [self show:YES];
        [self showPictureAsCard:YES];
        return;
    }
    NSIndexPath *path = [_list indexPathForItemAtPoint:CGPointMake(CGRectGetMidX(_list.bounds), p.y)];
    BKIOSSidebarNode *on = path.section == 1 && path ? [self nodeOf:[_source itemIdentifierForIndexPath:path]] : nil;
    if (on == _slotNode && on) {
        [self goToList:_slotNode.parent at:[[self listOf:_slotNode.parent] indexOfObjectIdenticalTo:_slotNode]];
        return;
    }
    if (!on) {
        NSIndexPath *end = [NSIndexPath indexPathForItem:[_source.snapshot numberOfItemsInSection:@1] - 1 inSection:1];
        if (end.item >= 0 && p.y < CGRectGetMaxY([_list layoutAttributesForItemAtIndexPath:end].frame)) return; // between two rows
        BKIOSSidebarNode *last = _roots.lastObject;
        if (last == _slotNode) last = _roots.count > 1u ? _roots[_roots.count - 2u] : nil;
        BKIOSSidebarNode *group = last.kind == BK_MSBL_ITEM_SECTION && !bk_sidebar_is_pinned(last) ? last : nil;
        [self goToList:group at:[self countWithoutSlot:group]];
        return;
    }
    if (on.kind == BK_MSBL_ITEM_SECTION) {
        [self goToList:on at:0u];
        return;
    }
    CGRect r = [_list layoutAttributesForItemAtIndexPath:path].frame;
    CGFloat h = fmax(1.0, r.size.height), down = p.y - r.origin.y;
    // The ring holds on too, but leaves half of the quarter above and below it to the places beside the row
    CGFloat ring = h * 0.25 - (_into == on ? fmin(BK_DRAG_HYSTERESIS, h * 0.125) : 0.0);
    if (down >= ring && down <= h - ring && bk_sidebar_can_nest(_dragged, on)) {
        BOOL changed = _cardSlot >= 0;
        _inGrid = NO;
        _cardSlot = -1;
        if (changed) [self show:YES];
        [self putRingOn:on];
        [self showPictureAsCard:NO];
        return;
    }
    BKIOSSidebarNode *parent = on.parent;
    NSUInteger at = [self indexWithoutSlot:on];
    int side = 0; // where the gap is already, above this row or below it
    if (_slotShown && !_into && !_inGrid && _slotNode.parent == parent) {
        NSUInteger gap = [[self listOf:parent] indexOfObjectIdenticalTo:_slotNode];
        side = gap == at ? -1 : gap == at + 1u ? 1 : 0;
    }
    if (bk_sidebar_past(down, h * 0.5, side)) {
        at++;
        if (bk_sidebar_is_folder(on) && on.children.count > 0u && on.expanded) {
            parent = on; // just below an open folder is its first row
            at = 0u;
        } else {
            // At the end of a folder a finger left of its rows means below the folder
            BOOL rtl = _list.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
            CGFloat in = rtl ? CGRectGetMaxX(r) - p.x : p.x - CGRectGetMinX(r);
            while (bk_sidebar_is_folder(parent) && at == [self countWithoutSlot:parent] && in < 24.0) {
                at = [self indexWithoutSlot:parent] + 1u;
                parent = parent.parent;
            }
        }
    }
    [self goToList:parent at:at];
}

/// The finger left the sidebar: the gap is again where the row came from.
- (void)leaveMove {
    if (!_dragged) return;
    [self putRingOn:nil];
    _inGrid = _homeCard >= 0;
    _cardSlot = _homeCard;
    if (_inGrid) [self hintIfListIsEmpty];
    else [self putSlotIn:_homeParent at:_homeIndex caption:nil];
    [self show:YES];
    [self showPictureAsCard:_inGrid];
}

/// The finger was lifted in the sidebar. Gives the item the row is now.
- (NSNumber *)dropMove {
    BKIOSSidebarNode *n = _dragged;
    if (!n) return nil;
    BkSidebarMove m = {BK_MSBL_MOVE_NONE, 0u, 0u};
    BKIOSSidebarNode *parent = _homeParent, *into = _into;
    NSUInteger at = _homeIndex;
    if (into) {
        m = (BkSidebarMove){BK_MSBL_MOVE_INTO, into.itemId, 0u};
    } else if (_inGrid) {
        if (_cardSlot != _homeCard) m = (BkSidebarMove){BK_MSBL_MOVE_PIN, 0u, (uint32_t)MAX(0, _cardSlot)};
    } else if (_slotShown) {
        parent = _slotNode.parent;
        at = [[self listOf:parent] indexOfObjectIdenticalTo:_slotNode];
        if (_homeCard >= 0 || parent != _homeParent || at != _homeIndex) m = [self moveIn:parent at:at];
    }
    // A place that is no folder yet: the app makes it one. Until it has, the row stays where it was
    if (m.kind == BK_MSBL_MOVE_NONE || (into && !bk_sidebar_is_folder(into))) {
        if (m.kind != BK_MSBL_MOVE_NONE) [_moves addObject:@[@(n.itemId), @(m.kind), @(m.target), @(m.index)]];
        [self endMove];
    } else {
        [self takeSlotOut];
        [_cards removeObjectIdenticalTo:n];
        n.flags &= ~BK_MSBL_IFLAG_PINNED;
        if (into) {
            parent = into;
            at = into.children.count;
        }
        if (m.kind == BK_MSBL_MOVE_PIN) n.flags |= BK_MSBL_IFLAG_PINNED;
        if (m.kind == BK_MSBL_MOVE_PIN && _cardsOn) {
            [_cards insertObject:n atIndex:MIN((NSUInteger)m.index, _cards.count)];
            n.parent = nil;
        } else {
            NSMutableArray *list = [self listOf:parent];
            [list insertObject:n atIndex:MIN(at, list.count)];
            n.parent = parent;
        }
        n.parentId = n.parent.itemId;
        [_moves addObject:@[@(n.itemId), @(m.kind), @(m.target), @(m.index)]];
        [self finishMove];
    }
    NSNumber *card = @(n.itemId | BKSidebarCardBit);
    return [_source indexPathForItemIdentifier:card] ? card : @(n.itemId);
}

- (void)finishMove {
    [self putRingOn:nil];
    _dragged = _homeParent = nil;
    _dragItem = nil;
    _homeCard = _cardSlot = -1;
    _inGrid = NO;
    [self show:YES];
    [self wake];
}

/// The drag is over. What was not dropped goes back.
- (void)endMove {
    BKIOSSidebarNode *n = _dragged;
    if (!n) return;
    [self takeSlotOut];
    if (_homeCard < 0) {
        NSMutableArray *list = [self listOf:_homeParent];
        [list insertObject:n atIndex:MIN(_homeIndex, list.count)];
    }
    [self finishMove];
}

/// The row under the finger, wide as in the list or small as a card. UIKit moves from one to the other.
- (UIDragPreview *)pictureAsCard:(BOOL)card {
    BKIOSSidebarNode *n = _dragged;
    CGFloat wide = fmax(120.0, _list.bounds.size.width - 2.0 * BKSidebarInset), scaled = [UIFontMetrics.defaultMetrics scaledValueForValue:44.0 compatibleWithTraitCollection:self.traitCollection];
    CGSize size = card ? CGSizeMake([self columns] == 2 ? floor((wide - BKSidebarGap) * 0.5) : wide, [self cardHeight]) : CGSizeMake(wide, scaled);
    BKIOSSidebarPlate *plate = [[BKIOSSidebarPlate alloc] initWithFrame:(CGRect){CGPointZero, size}];
    plate.overrideUserInterfaceStyle = self.overrideUserInterfaceStyle;
    plate.tintColor = self.view.tintColor;
    plate.asCard = card;
    BOOL filled = n.itemId == _selected;
    [plate showNode:n image:[self pictureOf:n] filled:filled];
    plate.backgroundColor = filled ? self.view.tintColor : UIColor.secondarySystemGroupedBackgroundColor;
    UIDragPreviewParameters *shape = [UIDragPreviewParameters new];
    shape.visiblePath = [UIBezierPath bezierPathWithRoundedRect:plate.bounds cornerRadius:card ? BKSidebarCardRadius : BKSidebarRowRadius];
    shape.backgroundColor = UIColor.clearColor;
    return [[UIDragPreview alloc] initWithView:plate parameters:shape];
}

- (void)showPictureAsCard:(BOOL)card {
    card = card && _cardsOn;
    if (_asCard == card || !_dragItem) return;
    _asCard = card;
    __weak typeof(self) weakSelf = self;
    _dragItem.previewProvider = ^UIDragPreview *{ return [weakSelf pictureAsCard:card]; };
}

// UICollectionViewDragDelegate
- (NSArray<UIDragItem *> *)collectionView:(UICollectionView *)cv itemsForBeginningDragSession:(id<UIDragSession>)session atIndexPath:(NSIndexPath *)path {
    (void)cv; (void)session;
    BKIOSSidebarNode *n = [self nodeOf:[_source itemIdentifierForIndexPath:path]];
    if (![self canDrag:n]) return @[];
    UIDragItem *item = [[UIDragItem alloc] initWithItemProvider:[NSItemProvider new]]; // nothing another app could take
    item.localObject = n;
    return @[item];
}
- (UIDragPreviewParameters *)liftOf:(NSIndexPath *)path {
    UICollectionViewCell *cell = [_list cellForItemAtIndexPath:path];
    if (!cell) return nil;
    UIDragPreviewParameters *p = [UIDragPreviewParameters new];
    BOOL card = path.section == 0;
    p.visiblePath = [UIBezierPath bezierPathWithRoundedRect:cell.bounds cornerRadius:card ? BKSidebarCardRadius : BKSidebarRowRadius];
    p.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    return p;
}
- (UIDragPreviewParameters *)collectionView:(UICollectionView *)cv dragPreviewParametersForItemAtIndexPath:(NSIndexPath *)path { (void)cv; return [self liftOf:path]; }
- (UIDragPreviewParameters *)collectionView:(UICollectionView *)cv dropPreviewParametersForItemAtIndexPath:(NSIndexPath *)path { (void)cv; return [self liftOf:path]; }
- (void)collectionView:(UICollectionView *)cv dragSessionWillBegin:(id<UIDragSession>)session {
    (void)cv;
    UIDragItem *item = session.items.firstObject;
    __weak typeof(self) weakSelf = self;
    // The row leaves the list once UIKit has its picture
    dispatch_async(dispatch_get_main_queue(), ^{
        BKIOSSidebarVC *s = weakSelf;
        if (s && s.list.hasActiveDrag) [s beginMoveOf:item.localObject item:item];
    });
}
- (void)collectionView:(UICollectionView *)cv dragSessionDidEnd:(id<UIDragSession>)session { (void)cv; (void)session; [self endMove]; }
- (BOOL)collectionView:(UICollectionView *)cv dragSessionIsRestrictedToDraggingApplication:(id<UIDragSession>)session { (void)cv; (void)session; return YES; }

// UICollectionViewDropDelegate
- (BOOL)collectionView:(UICollectionView *)cv canHandleDropSession:(id<UIDropSession>)session {
    (void)cv;
    return [session.localDragSession.items.firstObject.localObject isKindOfClass:BKIOSSidebarNode.class];
}
- (UICollectionViewDropProposal *)collectionView:(UICollectionView *)cv dropSessionDidUpdate:(id<UIDropSession>)session withDestinationIndexPath:(NSIndexPath *)path {
    (void)path;
    if (_dragged) [self followTo:[session locationInView:cv]];
    return [[UICollectionViewDropProposal alloc] initWithDropOperation:_dragged ? UIDropOperationMove : UIDropOperationCancel intent:UICollectionViewDropIntentUnspecified];
}
- (void)collectionView:(UICollectionView *)cv dropSessionDidExit:(id<UIDropSession>)session { (void)cv; (void)session; [self leaveMove]; }
- (void)collectionView:(UICollectionView *)cv performDropWithCoordinator:(id<UICollectionViewDropCoordinator>)coordinator {
    UIDragItem *item = coordinator.items.firstObject.dragItem;
    NSNumber *now = [self dropMove];
    NSIndexPath *path = now ? [_source indexPathForItemIdentifier:now] : nil;
    if (item && path && [cv cellForItemAtIndexPath:path]) [coordinator dropItem:item toItemAtIndexPath:path];
}
@end
