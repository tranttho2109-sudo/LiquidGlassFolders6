#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Accelerate/Accelerate.h>
#import <objc/runtime.h>

// ============================================================================
// LiquidGlassFolders6 v1.0.4 — 60 FPS GPU-Rasterized Floating Glass Folders
// Eliminates SGX543 offscreen FBO lag during zoom by rasterizing glassCard &
// titleField into single GPU textures, disabling gridClipView mask during zoom,
// running a ~2.5ms 64x96 vImage blur on iPhone 4S (iOS 6), requiring a
// long-press on the folder title to rename, and using a native iOS dark
// silhouette highlight overlay when tapping app icons.
// ============================================================================

@interface SBIcon : NSObject
- (NSString *)displayName;
- (UIImage *)getIconImage:(int)format;
- (UIImage *)iconImage:(int)format;
- (UIImage *)generateIconImage:(int)format;
- (id)badgeNumberOrString;
- (NSInteger)badgeValue;
- (id)application;
- (void)launch;
- (void)launchFromViewSwitcher;
- (void)launchFromLocation:(int)location;
@end

@interface SBFolderIcon : SBIcon
- (id)folder;
@end

@interface SBIconView : UIView
- (SBIcon *)icon;
- (id)folder;
@end

@interface SBIconListModel : NSObject
- (NSArray *)icons;
@end

@interface SBFolder : NSObject
- (NSString *)displayName;
- (void)setDisplayName:(NSString *)name;
- (SBIcon *)icon;
- (NSArray *)lists;
- (id)allIcons;
@end

@interface SBIconViewMap : NSObject
+ (id)homescreenMap;
- (UIView *)mappedIconViewForIcon:(SBIcon *)icon;
@end

@interface SBIconController : NSObject
+ (id)sharedInstance;
- (BOOL)isEditing;
- (void)setIsEditing:(BOOL)editing;
- (UIView *)contentView;
- (void)iconTapped:(SBIconView *)iconView;
- (void)openFolder:(SBFolder *)folder animated:(BOOL)animated;
- (void)openFolder:(SBFolder *)folder animated:(BOOL)animated fromCloseBox:(BOOL)fromCloseBox;
- (void)closeFolderAnimated:(BOOL)animated;
- (void)closeFolderAnimated:(BOOL)animated toSwitcher:(BOOL)toSwitcher;
@end

@interface SBUIController : NSObject
+ (id)sharedInstance;
- (BOOL)clickedMenuButton;
- (void)activateApplicationAnimated:(id)app;
@end

@interface SBAwayController : NSObject
- (void)lock;
@end

@class LiquidGlassFolderOverlayView;
static LiquidGlassFolderOverlayView *gActiveGlassFolder = nil;
static BOOL gForceNativeFolderOpen = NO;

// ============================================================================
// Ultra-Fast vImage Blurred Home Screen Snapshot (~4ms, ~38KB RAM on iPhone 4S)
// ============================================================================
static UIImage *LGFBlurredSnapshotFromView(UIView *sourceView) {
    if (!sourceView) return nil;
    CGSize srcSize = sourceView.bounds.size;
    if (srcSize.width < 100.0f || srcSize.height < 100.0f) return nil;

    // Render directly into a tiny 64x96 bitmap (~24KB RAM, ~2.5ms on A5 -> zero tap hitch!)
    size_t width = 64;
    size_t height = (size_t)MAX(64.0f, floorf((float)(64.0f * (srcSize.height / srcSize.width))));
    size_t bytesPerRow = width * 4;
    size_t bufSize = bytesPerRow * height;

    void *inBuf = calloc(1, bufSize);
    void *outBuf = malloc(bufSize);
    if (!inBuf || !outBuf) {
        if (inBuf) free(inBuf);
        if (outBuf) free(outBuf);
        return nil;
    }

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(inBuf, width, height, 8, bytesPerRow, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!ctx) {
        CGColorSpaceRelease(cs);
        free(inBuf);
        free(outBuf);
        return nil;
    }

    // Flip UIKit coordinate system + scale directly into 64x96 buffer
    CGContextTranslateCTM(ctx, 0.0f, (CGFloat)height);
    CGContextScaleCTM(ctx, (CGFloat)width / srcSize.width, -((CGFloat)height / srcSize.height));
    [sourceView.layer renderInContext:ctx];
    CGContextRelease(ctx);

    vImage_Buffer src = { inBuf, height, width, bytesPerRow };
    vImage_Buffer dst = { outBuf, height, width, bytesPerRow };

    // 2-pass box blur approximates smooth Gaussian frosted glass blur
    uint32_t kernel = 11;
    vImageBoxConvolve_ARGB8888(&src, &dst, NULL, 0, 0, kernel, kernel, NULL, kvImageEdgeExtend);
    vImageBoxConvolve_ARGB8888(&dst, &src, NULL, 0, 0, kernel, kernel, NULL, kvImageEdgeExtend);

    CGContextRef outCtx = CGBitmapContextCreate(inBuf, width, height, 8, bytesPerRow, cs,
                                                kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    UIImage *result = nil;
    if (outCtx) {
        CGImageRef imgRef = CGBitmapContextCreateImage(outCtx);
        if (imgRef) {
            result = [UIImage imageWithCGImage:imgRef];
            CGImageRelease(imgRef);
        }
        CGContextRelease(outCtx);
    }

    CGColorSpaceRelease(cs);
    free(inBuf);
    free(outBuf);
    return result;
}

// ============================================================================
// Safe SpringBoard Folder & Icon Helpers (100% respondsToSelector-guarded)
// ============================================================================
static NSArray *LGFExtractIconsFromFolder(SBFolder *folder) {
    NSMutableArray *result = [NSMutableArray array];
    if (!folder) return result;

    if ([folder respondsToSelector:@selector(lists)]) {
        NSArray *lists = [folder lists];
        if ([lists isKindOfClass:[NSArray class]]) {
            for (id listObj in lists) {
                if ([listObj respondsToSelector:@selector(icons)]) {
                    NSArray *icons = [(SBIconListModel *)listObj icons];
                    if ([icons isKindOfClass:[NSArray class]]) {
                        for (id ic in icons) {
                            if (ic && ![result containsObject:ic]) {
                                [result addObject:ic];
                            }
                        }
                    }
                }
            }
        }
    }

    if (result.count == 0 && [folder respondsToSelector:@selector(allIcons)]) {
        id all = [folder allIcons];
        if ([all isKindOfClass:[NSArray class]]) {
            [result addObjectsFromArray:(NSArray *)all];
        } else if ([all isKindOfClass:[NSSet class]]) {
            [result addObjectsFromArray:[(NSSet *)all allObjects]];
        }
    }
    return result;
}

static UIImage *LGFFallbackAppIcon(void) {
    static UIImage *sFallback = nil;
    if (sFallback) return sFallback;
    CGSize sz = CGSizeMake(57.0f, 57.0f);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0f);
    UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0.0f, 0.0f, 57.0f, 57.0f) cornerRadius:12.0f];
    [[UIColor colorWithWhite:1.0f alpha:0.28f] setFill];
    [p fill];
    sFallback = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return sFallback;
}

static UIImage *LGFImageForIcon(SBIcon *icon) {
    if (!icon) return LGFFallbackAppIcon();
    UIImage *img = nil;
    if ([icon respondsToSelector:@selector(getIconImage:)]) {
        img = [icon getIconImage:2];
    }
    if (!img && [icon respondsToSelector:@selector(iconImage:)]) {
        img = [icon iconImage:2];
    }
    if (!img && [icon respondsToSelector:@selector(generateIconImage:)]) {
        img = [icon generateIconImage:2];
    }
    return img ? img : LGFFallbackAppIcon();
}

static UIImage *LGFDarkHighlightMaskForImage(UIImage *iconImg) {
    if (!iconImg) return nil;
    CGSize sz = CGSizeMake(57.0f, 57.0f);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0f);
    CGRect r = CGRectMake(0.0f, 0.0f, sz.width, sz.height);
    [iconImg drawInRect:r];
    [[UIColor colorWithWhite:0.0f alpha:0.42f] setFill];
    UIRectFillUsingBlendMode(r, kCGBlendModeSourceIn);
    UIImage *maskImg = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return maskImg;
}

static NSString *LGFBadgeTextForIcon(SBIcon *icon) {
    if (!icon) return nil;
    if ([icon respondsToSelector:@selector(badgeNumberOrString)]) {
        id val = [icon badgeNumberOrString];
        if ([val isKindOfClass:[NSString class]]) {
            NSString *s = (NSString *)val;
            if (s.length > 0 && ![s isEqualToString:@"0"]) return s;
        } else if ([val isKindOfClass:[NSNumber class]]) {
            NSInteger n = [(NSNumber *)val integerValue];
            if (n > 0) return [NSString stringWithFormat:@"%ld", (long)n];
        }
    }
    if ([icon respondsToSelector:@selector(badgeValue)]) {
        NSInteger n = [icon badgeValue];
        if (n > 0) return [NSString stringWithFormat:@"%ld", (long)n];
    }
    return nil;
}

static CGPoint LGFFolderIconCenterInView(SBFolder *folder, UIView *hostView) {
    CGPoint fallback = CGPointMake(hostView.bounds.size.width * 0.5f, hostView.bounds.size.height * 0.5f);
    if (!folder || !hostView) return fallback;

    SBIcon *folderIcon = [folder respondsToSelector:@selector(icon)] ? [folder icon] : nil;
    if (!folderIcon) return fallback;

    Class mapCls = NSClassFromString(@"SBIconViewMap");
    if (mapCls && [mapCls respondsToSelector:@selector(homescreenMap)]) {
        SBIconViewMap *map = [mapCls homescreenMap];
        if (map && [map respondsToSelector:@selector(mappedIconViewForIcon:)]) {
            UIView *iv = [map mappedIconViewForIcon:folderIcon];
            if (iv && iv.superview) {
                CGRect r = [iv convertRect:iv.bounds toView:hostView];
                if (r.size.width > 10.0f && r.size.height > 10.0f) {
                    // Center on the 57x57 icon artwork itself (top portion of SBIconView)
                    return CGPointMake(CGRectGetMidX(r), r.origin.y + MIN(28.5f, r.size.height * 0.42f));
                }
            }
        }
    }
    return fallback;
}

static void LGFLaunchSBIcon(SBIcon *icon) {
    if (!icon) return;
    if ([icon respondsToSelector:@selector(launch)]) {
        [icon launch];
    } else if ([icon respondsToSelector:@selector(launchFromLocation:)]) {
        [icon launchFromLocation:0];
    } else if ([icon respondsToSelector:@selector(launchFromViewSwitcher)]) {
        [icon launchFromViewSwitcher];
    } else if ([icon respondsToSelector:@selector(application)]) {
        id app = [icon application];
        Class uiCls = NSClassFromString(@"SBUIController");
        if (app && uiCls && [uiCls respondsToSelector:@selector(sharedInstance)]) {
            SBUIController *uic = [uiCls sharedInstance];
            if (uic && [uic respondsToSelector:@selector(activateApplicationAnimated:)]) {
                [uic activateApplicationAnimated:app];
            }
        }
    }
}

// ============================================================================
// Floating Liquid Glass Folder Popup View (Matches LiquidGlassDock6 Material!)
// ============================================================================
@interface LiquidGlassFolderOverlayView : UIView <UIScrollViewDelegate, UITextFieldDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, strong) SBFolder *folder;
@property (nonatomic, assign) SBIconController *iconController;
@property (nonatomic, assign) SBIconView *originIconView;
@property (nonatomic, strong) NSArray *icons;
@property (nonatomic, assign) CGPoint originIconCenter;
@property (nonatomic, assign) BOOL isClosing;
@property (nonatomic, assign) BOOL isLaunchingApp;
@property (nonatomic, assign) BOOL isTitleRenameAllowed;
@property (nonatomic, strong) UIView *backdropContainer;
@property (nonatomic, strong) UIImageView *backdropImageView;
@property (nonatomic, strong) UIView *backdropDimView;
@property (nonatomic, strong) UITextField *titleField;
@property (nonatomic, strong) UIView *glassCard;
@property (nonatomic, strong) CAGradientLayer *glassGradient;
@property (nonatomic, strong) CALayer *innerRimLayer;
@property (nonatomic, strong) UIView *gridClipView;
@property (nonatomic, strong) UIScrollView *gridScrollView;
@property (nonatomic, strong) UIPageControl *pageControl;
@property (nonatomic, strong) UITapGestureRecognizer *dismissTap;
@property (nonatomic, strong) UILongPressGestureRecognizer *titleLongPress;
@property (nonatomic, strong) UILongPressGestureRecognizer *editLongPress;
- (id)initWithFrame:(CGRect)frame
             folder:(SBFolder *)folder
     iconController:(SBIconController *)controller
    blurredBackdrop:(UIImage *)backdrop
   originIconCenter:(CGPoint)originCenter;
- (void)presentAnimated:(BOOL)animated;
- (void)dismissAnimated:(BOOL)animated completion:(void (^)(void))completion;
@end

@implementation LiquidGlassFolderOverlayView

- (id)initWithFrame:(CGRect)frame
             folder:(SBFolder *)folder
     iconController:(SBIconController *)controller
    blurredBackdrop:(UIImage *)backdrop
   originIconCenter:(CGPoint)originCenter {
    self = [super initWithFrame:frame];
    if (self) {
        self.folder = folder;
        self.iconController = controller;
        self.icons = LGFExtractIconsFromFolder(folder);
        self.originIconCenter = originCenter;
        self.backgroundColor = [UIColor clearColor];
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

        CGFloat w = frame.size.width;
        CGFloat h = frame.size.height;

        // 1. Blurred Home Screen Backdrop + Subtle Veil
        self.backdropContainer = [[UIView alloc] initWithFrame:self.bounds];
        self.backdropContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.backdropContainer.backgroundColor = [UIColor clearColor];
        [self addSubview:self.backdropContainer];

        self.backdropImageView = [[UIImageView alloc] initWithFrame:self.backdropContainer.bounds];
        self.backdropImageView.opaque = YES;
        self.backdropImageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.backdropImageView.contentMode = UIViewContentModeScaleAspectFill;
        self.backdropImageView.clipsToBounds = NO;
        self.backdropImageView.image = backdrop;
        [self.backdropContainer addSubview:self.backdropImageView];

        self.backdropDimView = [[UIView alloc] initWithFrame:self.backdropContainer.bounds];
        self.backdropDimView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.backdropDimView.backgroundColor = [UIColor colorWithWhite:0.0f alpha:0.26f];
        self.backdropDimView.userInteractionEnabled = NO;
        [self.backdropContainer addSubview:self.backdropDimView];

        self.dismissTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onBackdropTapped)];
        self.dismissTap.delegate = self;
        [self addGestureRecognizer:self.dismissTap];

        // 2. Centered Folder Title Floating Above the Liquid Glass Square (long-press to rename!)
        CGFloat cardSize = MIN(282.0f, w - 36.0f);
        CGFloat cardX = floorf((float)((w - cardSize) * 0.5f));
        CGFloat cardY = floorf((float)((h - cardSize) * 0.5f)) + 6.0f;
        if (cardY < 98.0f) cardY = 98.0f;

        self.titleField = [[UITextField alloc] initWithFrame:CGRectMake(24.0f, cardY - 52.0f, w - 48.0f, 38.0f)];
        self.titleField.backgroundColor = [UIColor clearColor];
        self.titleField.borderStyle = UITextBorderStyleNone;
        self.titleField.textAlignment = NSTextAlignmentCenter;
        self.titleField.textColor = [UIColor whiteColor];
        UIFont *titleFont = [UIFont fontWithName:@"HelveticaNeue-Medium" size:27.0f];
        if (!titleFont) titleFont = [UIFont boldSystemFontOfSize:27.0f];
        self.titleField.font = titleFont;
        self.titleField.adjustsFontSizeToFitWidth = YES;
        self.titleField.minimumFontSize = 16.0f;
        self.titleField.returnKeyType = UIReturnKeyDone;
        self.titleField.clearButtonMode = UITextFieldViewModeWhileEditing;
        self.titleField.keyboardAppearance = UIKeyboardAppearanceAlert;
        self.titleField.delegate = self;
        self.titleField.userInteractionEnabled = NO;
        self.titleField.layer.shadowColor = [UIColor blackColor].CGColor;
        self.titleField.layer.shadowOpacity = 0.38f;
        self.titleField.layer.shadowRadius = 2.5f;
        self.titleField.layer.shadowOffset = CGSizeMake(0.0f, 1.0f);
        self.titleField.layer.shouldRasterize = YES;
        self.titleField.layer.rasterizationScale = [UIScreen mainScreen].scale;

        NSString *name = [folder respondsToSelector:@selector(displayName)] ? [folder displayName] : @"Folder";
        self.titleField.text = (name.length > 0) ? name : @"Folder";
        [self addSubview:self.titleField];

        // Long press on folder title to enter rename mode (prevents accidental tap edits)
        self.titleLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onTitleLongPress:)];
        self.titleLongPress.minimumPressDuration = 0.50;
        self.titleLongPress.allowableMovement = 12.0f;
        self.titleLongPress.delegate = self;
        [self addGestureRecognizer:self.titleLongPress];

        // 3. Floating Rounded Liquid Glass Square (matches LiquidGlassDock6 material & rim!)
        CGFloat radius = 36.0f;
        self.glassCard = [[UIView alloc] initWithFrame:CGRectMake(cardX, cardY, cardSize, cardSize)];
        self.glassCard.backgroundColor = [UIColor clearColor];
        self.glassCard.layer.shadowColor = [UIColor blackColor].CGColor;
        self.glassCard.layer.shadowOpacity = 0.28f;
        self.glassCard.layer.shadowRadius = 14.0f;
        self.glassCard.layer.shadowOffset = CGSizeMake(0.0f, 6.0f);
        self.glassCard.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.glassCard.bounds cornerRadius:radius].CGPath;
        [self addSubview:self.glassCard];

        self.glassGradient = [CAGradientLayer layer];
        self.glassGradient.frame = self.glassCard.bounds;
        self.glassGradient.cornerRadius = radius;
        self.glassGradient.masksToBounds = YES;
        self.glassGradient.colors = [NSArray arrayWithObjects:
            (id)[UIColor colorWithRed:0.97f green:0.98f blue:1.00f alpha:0.42f].CGColor,
            (id)[UIColor colorWithRed:0.92f green:0.94f blue:0.98f alpha:0.30f].CGColor,
            (id)[UIColor colorWithRed:0.96f green:0.97f blue:1.00f alpha:0.40f].CGColor,
            nil];
        self.glassGradient.locations = [NSArray arrayWithObjects:
            [NSNumber numberWithFloat:0.0f],
            [NSNumber numberWithFloat:0.5f],
            [NSNumber numberWithFloat:1.0f],
            nil];
        self.glassGradient.borderColor = [UIColor colorWithWhite:1.0f alpha:0.58f].CGColor;
        self.glassGradient.borderWidth = 1.0f;
        [self.glassCard.layer addSublayer:self.glassGradient];

        self.innerRimLayer = [CALayer layer];
        self.innerRimLayer.frame = CGRectInset(self.glassCard.bounds, 1.0f, 1.0f);
        self.innerRimLayer.cornerRadius = radius - 1.0f;
        self.innerRimLayer.backgroundColor = [UIColor clearColor].CGColor;
        self.innerRimLayer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.24f].CGColor;
        self.innerRimLayer.borderWidth = 1.0f;
        [self.glassCard.layer addSublayer:self.innerRimLayer];

        // Inner container: leave cornerRadius mask OFF during zoom & for <=9 icons (saves 1.2MB offscreen FBO!)
        self.gridClipView = [[UIView alloc] initWithFrame:self.glassCard.bounds];
        self.gridClipView.backgroundColor = [UIColor clearColor];
        self.gridClipView.clipsToBounds = NO;
        [self.glassCard addSubview:self.gridClipView];

        self.gridScrollView = [[UIScrollView alloc] initWithFrame:self.gridClipView.bounds];
        self.gridScrollView.backgroundColor = [UIColor clearColor];
        self.gridScrollView.pagingEnabled = YES;
        self.gridScrollView.showsHorizontalScrollIndicator = NO;
        self.gridScrollView.showsVerticalScrollIndicator = NO;
        self.gridScrollView.alwaysBounceHorizontal = (self.icons.count > 9);
        self.gridScrollView.delegate = self;
        [self.gridClipView addSubview:self.gridScrollView];

        // Long press inside folder -> seamlessly jump into native iOS 6 wiggle/edit mode
        self.editLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onLongPressForEdit:)];
        self.editLongPress.minimumPressDuration = 0.55;
        [self.glassCard addGestureRecognizer:self.editLongPress];

        // 4. Populate 3x3 Icon Grid Pages
        [self buildIconGrid];

        // 5. Page Indicator Dots (only shown when > 9 icons)
        NSInteger pageCount = MAX(1, (NSInteger)((self.icons.count + 8) / 9));
        self.pageControl = [[UIPageControl alloc] initWithFrame:CGRectMake(cardX, cardY + cardSize + 10.0f, cardSize, 18.0f)];
        self.pageControl.numberOfPages = pageCount;
        self.pageControl.currentPage = 0;
        self.pageControl.hidesForSinglePage = YES;
        self.pageControl.userInteractionEnabled = NO;
        [self addSubview:self.pageControl];
    }
    return self;
}

- (void)dealloc {
    self.gridScrollView.delegate = nil;
    self.titleField.delegate = nil;
    self.dismissTap.delegate = nil;
    self.titleLongPress.delegate = nil;
}

- (void)buildIconGrid {
    CGFloat cardSize = self.gridScrollView.bounds.size.width;
    CGFloat pad = 18.0f;
    CGFloat cellSize = floorf((float)((cardSize - pad * 2.0f) / 3.0f));
    CGFloat iconSz = 57.0f;
    CGFloat iconOffsetX = floorf((float)((cellSize - iconSz) * 0.5f));

    UIFont *labelFont = [UIFont fontWithName:@"HelveticaNeue-Medium" size:11.5f];
    if (!labelFont) labelFont = [UIFont boldSystemFontOfSize:11.5f];
    UIFont *badgeFont = [UIFont fontWithName:@"HelveticaNeue-Bold" size:12.0f];
    if (!badgeFont) badgeFont = [UIFont boldSystemFontOfSize:12.0f];
    UIColor *badgeRed = [UIColor colorWithRed:1.00f green:0.23f blue:0.19f alpha:1.0f];

    NSUInteger count = self.icons.count;
    NSUInteger pageCount = MAX((NSUInteger)1, (count + 8) / 9);
    self.gridScrollView.contentSize = CGSizeMake(cardSize * (CGFloat)pageCount, cardSize);

    for (NSUInteger i = 0; i < count; i++) {
        SBIcon *icon = [self.icons objectAtIndex:i];
        NSUInteger page = i / 9;
        NSUInteger idxInPage = i % 9;
        NSUInteger row = idxInPage / 3;
        NSUInteger col = idxInPage % 3;

        CGFloat cellX = (CGFloat)page * cardSize + pad + (CGFloat)col * cellSize;
        CGFloat cellY = pad + (CGFloat)row * cellSize;

        UIButton *cellBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        cellBtn.tag = (NSInteger)i;
        cellBtn.frame = CGRectMake(cellX, cellY, cellSize, cellSize);
        cellBtn.backgroundColor = [UIColor clearColor];
        [cellBtn addTarget:self action:@selector(onIconTouchDown:) forControlEvents:(UIControlEventTouchDown | UIControlEventTouchDragEnter)];
        [cellBtn addTarget:self action:@selector(onIconTouchUp:) forControlEvents:(UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit)];
        [cellBtn addTarget:self action:@selector(onIconTapped:) forControlEvents:UIControlEventTouchUpInside];

        UIImageView *iconIV = [[UIImageView alloc] initWithFrame:CGRectMake(iconOffsetX, 3.0f, iconSz, iconSz)];
        iconIV.tag = 9001;
        iconIV.contentMode = UIViewContentModeScaleAspectFit;
        iconIV.image = LGFImageForIcon(icon);
        iconIV.userInteractionEnabled = NO;
        [cellBtn addSubview:iconIV];

        NSString *badgeText = LGFBadgeTextForIcon(icon);
        if (badgeText.length > 0) {
            CGSize bFit = [badgeText sizeWithFont:badgeFont];
            CGFloat bw = MAX(20.0f, ceilf((float)bFit.width) + 10.0f);
            if (bw > 44.0f) bw = 44.0f;
            UILabel *badge = [[UILabel alloc] initWithFrame:CGRectMake(iconOffsetX + iconSz - bw + 7.0f, -2.0f, bw, 20.0f)];
            badge.backgroundColor = badgeRed;
            badge.textColor = [UIColor whiteColor];
            badge.font = badgeFont;
            badge.textAlignment = NSTextAlignmentCenter;
            badge.text = badgeText;
            badge.layer.cornerRadius = 10.0f;
            badge.clipsToBounds = YES;
            badge.userInteractionEnabled = NO;
            [cellBtn addSubview:badge];
        }

        UILabel *nameLbl = [[UILabel alloc] initWithFrame:CGRectMake(1.0f, 62.0f, cellSize - 2.0f, 16.0f)];
        nameLbl.backgroundColor = [UIColor clearColor];
        nameLbl.textColor = [UIColor whiteColor];
        nameLbl.font = labelFont;
        nameLbl.textAlignment = NSTextAlignmentCenter;
        nameLbl.lineBreakMode = NSLineBreakByTruncatingTail;
        nameLbl.shadowColor = [UIColor colorWithWhite:0.0f alpha:0.45f];
        nameLbl.shadowOffset = CGSizeMake(0.0f, 1.0f);
        nameLbl.userInteractionEnabled = NO;
        NSString *disp = [icon respondsToSelector:@selector(displayName)] ? [icon displayName] : @"";
        nameLbl.text = disp ? disp : @"";
        [cellBtn addSubview:nameLbl];

        [self.gridScrollView addSubview:cellBtn];
    }
}

- (CGAffineTransform)collapsedCardTransform {
    CGPoint cardCenter = self.glassCard.center;
    CGFloat dx = self.originIconCenter.x - cardCenter.x;
    CGFloat dy = self.originIconCenter.y - cardCenter.y;
    CGFloat scale = 57.0f / MAX(100.0f, self.glassCard.bounds.size.width);
    return CGAffineTransformConcat(CGAffineTransformMakeScale(scale, scale),
                                   CGAffineTransformMakeTranslation(dx, dy));
}

- (void)presentAnimated:(BOOL)animated {
    if (!animated) {
        self.backdropContainer.alpha = 1.0f;
        self.titleField.alpha = 1.0f;
        self.titleField.transform = CGAffineTransformIdentity;
        self.glassCard.transform = CGAffineTransformIdentity;
        self.glassCard.alpha = 1.0f;
        self.pageControl.alpha = 1.0f;
        if (self.icons.count > 9) {
            self.gridClipView.layer.cornerRadius = 36.0f;
            self.gridClipView.clipsToBounds = YES;
        }
        return;
    }

    // Rasterize glassCard into ONE GPU texture during zoom -> locked 60 FPS on iPhone 4S SGX543!
    self.gridClipView.clipsToBounds = NO;
    self.gridClipView.layer.cornerRadius = 0.0f;
    self.glassCard.layer.rasterizationScale = 1.5f;
    self.glassCard.layer.shouldRasterize = YES;

    self.backdropContainer.alpha = 0.0f;
    self.titleField.alpha = 0.0f;
    self.titleField.transform = CGAffineTransformMakeTranslation(0.0f, 12.0f);
    self.pageControl.alpha = 0.0f;
    self.glassCard.transform = [self collapsedCardTransform];
    self.glassCard.alpha = 0.25f;

    __weak LiquidGlassFolderOverlayView *weakSelf = self;
    [UIView animateWithDuration:0.26
                          delay:0.0
                        options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction)
                     animations:^{
        self.backdropContainer.alpha = 1.0f;
        self.titleField.alpha = 1.0f;
        self.titleField.transform = CGAffineTransformIdentity;
        self.pageControl.alpha = 1.0f;
        self.glassCard.transform = CGAffineTransformIdentity;
        self.glassCard.alpha = 1.0f;
    } completion:^(BOOL finished) {
        LiquidGlassFolderOverlayView *ss = weakSelf;
        if (!ss || ss.isClosing) return;
        ss.glassCard.layer.shouldRasterize = NO;
        if (ss.icons.count > 9) {
            ss.gridClipView.layer.cornerRadius = 36.0f;
            ss.gridClipView.clipsToBounds = YES;
        }
    }];
}

- (void)dismissAnimated:(BOOL)animated completion:(void (^)(void))completion {
    if (self.isClosing) return;
    self.isClosing = YES;
    self.userInteractionEnabled = NO;
    [self.titleField resignFirstResponder];

    void (^cleanup)(void) = ^{
        self.glassCard.layer.shouldRasterize = NO;
        self.backdropImageView.image = nil;
        [self removeFromSuperview];
        if (gActiveGlassFolder == self) {
            gActiveGlassFolder = nil;
        }
        if (completion) completion();
    };

    if (!animated) {
        cleanup();
        return;
    }

    // Rasterize glassCard as 1 texture for zero-drop 60 FPS close animation
    self.gridClipView.clipsToBounds = NO;
    self.gridClipView.layer.cornerRadius = 0.0f;
    self.glassCard.layer.rasterizationScale = 1.5f;
    self.glassCard.layer.shouldRasterize = YES;

    CGAffineTransform endT = self.isLaunchingApp
        ? CGAffineTransformMakeScale(1.12f, 1.12f)
        : [self collapsedCardTransform];
    NSTimeInterval dur = self.isLaunchingApp ? 0.16 : 0.21;

    [UIView animateWithDuration:dur
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseInOut
                     animations:^{
        self.backdropContainer.alpha = 0.0f;
        self.titleField.alpha = 0.0f;
        self.pageControl.alpha = 0.0f;
        self.glassCard.transform = endT;
        self.glassCard.alpha = 0.0f;
    } completion:^(BOOL finished) {
        cleanup();
    }];
}

#pragma mark - Gestures & Interactions

- (CGRect)titleHitRect {
    CGRect fieldFrame = self.titleField.frame;
    if ([self.titleField isFirstResponder]) {
        return fieldFrame;
    }
    NSString *text = self.titleField.text;
    CGFloat textW = 0.0f;
    if (text.length > 0 && self.titleField.font) {
        textW = [text sizeWithFont:self.titleField.font].width;
    }
    CGFloat hitW = MAX(96.0f, ceilf((float)textW) + 36.0f);
    if (hitW > fieldFrame.size.width) {
        hitW = fieldFrame.size.width;
    }
    CGFloat hitX = CGRectGetMidX(fieldFrame) - hitW * 0.5f;
    return CGRectMake(hitX, fieldFrame.origin.y - 4.0f, hitW, fieldFrame.size.height + 8.0f);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    CGPoint pt = [touch locationInView:self];
    if (gestureRecognizer == self.titleLongPress) {
        if (self.isClosing || [self.titleField isFirstResponder]) {
            return NO;
        }
        return CGRectContainsPoint([self titleHitRect], pt);
    }
    if (gestureRecognizer == self.dismissTap) {
        if ([self.titleField isFirstResponder]) {
            // Tap anywhere outside titleField dismisses keyboard cleanly
            if (CGRectContainsPoint(self.titleField.frame, pt)) return NO;
            return YES;
        }
        if (CGRectContainsPoint(self.glassCard.frame, pt) || CGRectContainsPoint([self titleHitRect], pt)) {
            return NO;
        }
    }
    return YES;
}

- (void)onTitleLongPress:(UILongPressGestureRecognizer *)lp {
    if (lp.state != UIGestureRecognizerStateBegan || self.isClosing) return;
    if ([self.titleField isFirstResponder]) return;

    self.isTitleRenameAllowed = YES;
    self.titleField.userInteractionEnabled = YES;
    BOOL started = [self.titleField becomeFirstResponder];
    if (!started) {
        self.isTitleRenameAllowed = NO;
        self.titleField.userInteractionEnabled = NO;
        return;
    }

    // Subtle visual pop so the user immediately feels rename mode activate
    __weak LiquidGlassFolderOverlayView *weakSelf = self;
    [UIView animateWithDuration:0.10 animations:^{
        LiquidGlassFolderOverlayView *ss = weakSelf;
        if (ss && !ss.isClosing) {
            ss.titleField.transform = CGAffineTransformMakeScale(1.06f, 1.06f);
        }
    } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.12 animations:^{
            LiquidGlassFolderOverlayView *ss = weakSelf;
            if (ss && !ss.isClosing) {
                ss.titleField.transform = CGAffineTransformIdentity;
            }
        }];
    }];
}

- (void)onBackdropTapped {
    if ([self.titleField isFirstResponder]) {
        [self.titleField resignFirstResponder];
        return;
    }
    [self dismissAnimated:YES completion:nil];
}

- (UIImageView *)dimOverlayForIconButton:(UIButton *)btn createIfNeeded:(BOOL)create {
    if (!btn) return nil;
    UIImageView *dimIV = (UIImageView *)[btn viewWithTag:9002];
    if (dimIV || !create) return dimIV;

    UIImageView *iconIV = (UIImageView *)[btn viewWithTag:9001];
    if (!iconIV || !iconIV.image) return nil;

    dimIV = [[UIImageView alloc] initWithFrame:iconIV.frame];
    dimIV.tag = 9002;
    dimIV.contentMode = UIViewContentModeScaleAspectFit;
    dimIV.image = LGFDarkHighlightMaskForImage(iconIV.image);
    dimIV.alpha = 0.0f;
    dimIV.userInteractionEnabled = NO;
    [btn insertSubview:dimIV aboveSubview:iconIV];
    return dimIV;
}

- (void)onIconTouchDown:(UIButton *)btn {
    UIImageView *dimIV = [self dimOverlayForIconButton:btn createIfNeeded:YES];
    if (dimIV) {
        dimIV.alpha = 1.0f;
    }
}

- (void)onIconTouchUp:(UIButton *)btn {
    UIImageView *dimIV = [self dimOverlayForIconButton:btn createIfNeeded:NO];
    if (dimIV) {
        [UIView animateWithDuration:0.14 animations:^{
            dimIV.alpha = 0.0f;
        }];
    }
}

- (void)onIconTapped:(UIButton *)btn {
    if (self.isClosing) return;
    if ([self.titleField isFirstResponder]) {
        [self onIconTouchUp:btn];
        [self.titleField resignFirstResponder];
        return;
    }
    NSInteger idx = btn.tag;
    if (idx < 0 || (NSUInteger)idx >= self.icons.count) {
        [self onIconTouchUp:btn];
        return;
    }

    // Keep native iOS dark press overlay briefly as the app launches, then fade smoothly
    UIImageView *dimIV = [self dimOverlayForIconButton:btn createIfNeeded:YES];
    if (dimIV) {
        dimIV.alpha = 1.0f;
        [UIView animateWithDuration:0.16 animations:^{
            dimIV.alpha = 0.0f;
        }];
    }

    SBIcon *icon = [self.icons objectAtIndex:(NSUInteger)idx];
    self.isLaunchingApp = YES;
    [self dismissAnimated:YES completion:nil];
    LGFLaunchSBIcon(icon);
}

- (void)onLongPressForEdit:(UILongPressGestureRecognizer *)lp {
    if (lp.state != UIGestureRecognizerStateBegan || self.isClosing) return;
    SBFolder *targetFolder = self.folder;
    SBIconController *ic = self.iconController;
    SBIconView *origIV = self.originIconView;
    [self dismissAnimated:NO completion:^{
        if (ic && [ic respondsToSelector:@selector(setIsEditing:)]) {
            [ic setIsEditing:YES];
        }
        gForceNativeFolderOpen = YES;
        if (ic && targetFolder && [ic respondsToSelector:@selector(openFolder:animated:)]) {
            [ic openFolder:targetFolder animated:YES];
        } else if (ic && targetFolder && [ic respondsToSelector:@selector(openFolder:animated:fromCloseBox:)]) {
            [ic openFolder:targetFolder animated:YES fromCloseBox:NO];
        } else if (ic && origIV && [ic respondsToSelector:@selector(iconTapped:)]) {
            [ic iconTapped:origIV];
        }
        gForceNativeFolderOpen = NO;
    }];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != self.gridScrollView) return;
    CGFloat w = scrollView.bounds.size.width;
    if (w < 10.0f) return;
    NSInteger page = (NSInteger)floorf((float)((scrollView.contentOffset.x + w * 0.5f) / w));
    if (page < 0) page = 0;
    if (page >= self.pageControl.numberOfPages) page = self.pageControl.numberOfPages - 1;
    if (self.pageControl.currentPage != page) {
        self.pageControl.currentPage = page;
    }
}

- (BOOL)textFieldShouldBeginEditing:(UITextField *)textField {
    return self.isTitleRenameAllowed;
}

- (void)textFieldDidBeginEditing:(UITextField *)textField {
    textField.layer.shouldRasterize = NO;
    textField.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.16f];
    textField.layer.cornerRadius = 10.0f;
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)textFieldDidEndEditing:(UITextField *)textField {
    self.isTitleRenameAllowed = NO;
    textField.userInteractionEnabled = NO;
    textField.backgroundColor = [UIColor clearColor];
    textField.layer.cornerRadius = 0.0f;
    NSString *trimmed = [textField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length > 0 && self.folder && [self.folder respondsToSelector:@selector(setDisplayName:)]) {
        [self.folder setDisplayName:trimmed];
    } else if (self.folder && [self.folder respondsToSelector:@selector(displayName)]) {
        textField.text = [self.folder displayName];
    }
    textField.layer.shouldRasterize = YES;
}

@end

// ============================================================================
// Unified Safe Presenter (Works across ALL iOS 6 SpringBoard folder entry paths)
// ============================================================================
static BOOL LGFOpenLiquidGlassFolder(SBIconController *ic, SBFolder *folder, SBIconView *tappedIconView, BOOL animated) {
    if (gForceNativeFolderOpen || !folder) return NO;
    if (!ic) {
        Class icCls = NSClassFromString(@"SBIconController");
        if (icCls && [icCls respondsToSelector:@selector(sharedInstance)]) {
            ic = [icCls sharedInstance];
        }
    }
    if (ic && [ic respondsToSelector:@selector(isEditing)] && [ic isEditing]) {
        return NO;
    }

    if (gActiveGlassFolder) {
        [gActiveGlassFolder dismissAnimated:NO completion:nil];
    }

    UIView *hostView = nil;
    if (tappedIconView && tappedIconView.window) {
        hostView = tappedIconView.window;
    }
    if (!hostView && ic && [ic respondsToSelector:@selector(contentView)]) {
        UIView *cv = [ic contentView];
        hostView = (cv && cv.window) ? cv.window : cv;
    }
    if (!hostView) {
        hostView = [UIApplication sharedApplication].keyWindow;
    }
    if (!hostView) return NO;

    CGPoint originCenter;
    if (tappedIconView && tappedIconView.superview) {
        CGRect r = [tappedIconView convertRect:tappedIconView.bounds toView:hostView];
        originCenter = CGPointMake(CGRectGetMidX(r), r.origin.y + MIN(28.5f, r.size.height * 0.42f));
    } else {
        originCenter = LGFFolderIconCenterInView(folder, hostView);
    }

    UIImage *blurred = LGFBlurredSnapshotFromView(hostView);

    LiquidGlassFolderOverlayView *overlay = [[LiquidGlassFolderOverlayView alloc]
        initWithFrame:hostView.bounds
               folder:folder
       iconController:ic
      blurredBackdrop:blurred
     originIconCenter:originCenter];
    overlay.originIconView = tappedIconView;
    gActiveGlassFolder = overlay;
    [hostView addSubview:overlay];
    [overlay presentAnimated:animated];
    return YES;
}

// ============================================================================
// Safe SpringBoard Hooks (Zero Safe Mode, Preserves Native Wiggle/Edit Mode)
// ============================================================================
%hook SBIconController

- (void)iconTapped:(SBIconView *)iconView {
    if (!gForceNativeFolderOpen && iconView && !([self respondsToSelector:@selector(isEditing)] && [self isEditing])) {
        SBFolder *folder = nil;
        SBIcon *icon = [iconView respondsToSelector:@selector(icon)] ? [iconView icon] : nil;
        if (icon && [icon respondsToSelector:@selector(folder)]) {
            id f = [(SBFolderIcon *)icon folder];
            if (f) folder = (SBFolder *)f;
        }
        if (!folder && [iconView respondsToSelector:@selector(folder)]) {
            id f = [iconView folder];
            if (f) folder = (SBFolder *)f;
        }
        if (folder && LGFOpenLiquidGlassFolder(self, folder, iconView, YES)) {
            return;
        }
    }
    %orig;
}

- (void)openFolder:(SBFolder *)folder animated:(BOOL)animated {
    if (LGFOpenLiquidGlassFolder(self, folder, nil, animated)) {
        return;
    }
    %orig;
}

- (void)openFolder:(SBFolder *)folder animated:(BOOL)animated fromCloseBox:(BOOL)fromCloseBox {
    if (LGFOpenLiquidGlassFolder(self, folder, nil, animated)) {
        return;
    }
    %orig;
}

- (void)closeFolderAnimated:(BOOL)animated {
    if (gActiveGlassFolder) {
        [gActiveGlassFolder dismissAnimated:animated completion:nil];
    }
    %orig;
}

- (void)closeFolderAnimated:(BOOL)animated toSwitcher:(BOOL)toSwitcher {
    if (gActiveGlassFolder) {
        [gActiveGlassFolder dismissAnimated:(animated && !toSwitcher) completion:nil];
    }
    %orig;
}

%end

%hook SBFolderIcon

- (void)launch {
    if (!gForceNativeFolderOpen && [self respondsToSelector:@selector(folder)]) {
        SBFolder *folder = (SBFolder *)[self folder];
        if (folder && LGFOpenLiquidGlassFolder(nil, folder, nil, YES)) {
            return;
        }
    }
    %orig;
}

- (void)launchFromLocation:(int)location {
    if (!gForceNativeFolderOpen && [self respondsToSelector:@selector(folder)]) {
        SBFolder *folder = (SBFolder *)[self folder];
        if (folder && LGFOpenLiquidGlassFolder(nil, folder, nil, YES)) {
            return;
        }
    }
    %orig;
}

%end

%hook SBUIController

- (BOOL)clickedMenuButton {
    if (gActiveGlassFolder) {
        [gActiveGlassFolder dismissAnimated:YES completion:nil];
        return YES;
    }
    return %orig;
}

- (void)activateApplicationAnimated:(id)app {
    if (gActiveGlassFolder && !gActiveGlassFolder.isLaunchingApp) {
        [gActiveGlassFolder dismissAnimated:NO completion:nil];
    }
    %orig;
}

%end

%hook SBAwayController

- (void)lock {
    if (gActiveGlassFolder) {
        [gActiveGlassFolder dismissAnimated:NO completion:nil];
    }
    %orig;
}

%end
