#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One row of the menu-bar item's menu. A row with an empty title is a separator.
@interface MDKMenuEntry : NSObject
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, readonly) BOOL checked;
@property (nonatomic, copy, readonly, nullable) void (^action)(void);

- (instancetype)initWithTitle:(NSString *)title
                      enabled:(BOOL)enabled
                      checked:(BOOL)checked
                       action:(nullable void (^)(void))action NS_DESIGNATED_INITIALIZER;
+ (instancetype)separator;
- (instancetype)init NS_UNAVAILABLE;
@end

typedef NS_ENUM(NSInteger, MDKFirstCloseResult) {
    /// AppKit's alert could not be shown (not on a Mac).
    MDKFirstCloseResultUnavailable = 0,
    MDKFirstCloseResultKeepInMenuBar = 1,
    MDKFirstCloseResultQuit = 2,
};

/// AppKit from a UIKit app on the Mac (Mac Catalyst or "Designed for iPad").
///
/// UIKit apps cannot import AppKit, so this reaches the AppKit classes at run
/// time. Every method does nothing and returns NO or Unavailable when AppKit is
/// not loaded, so it is safe to call from iOS, iPadOS and visionOS builds.
NS_SWIFT_UI_ACTOR
@interface MDKAppKitBridge : NSObject

@property (class, nonatomic, readonly) BOOL isAvailable;

/// Puts an item in the menu bar with an SF Symbol. Returns NO if it could not.
+ (BOOL)installStatusItemWithSymbolName:(NSString *)symbolName toolTip:(NSString *)toolTip;
+ (void)removeStatusItem;
@property (class, nonatomic, readonly) BOOL hasStatusItem;
+ (void)setStatusMenuEntries:(NSArray<MDKMenuEntry *> *)entries;

/// YES uses the regular activation policy (Dock and ⌘-Tab), NO the accessory
/// policy (menu bar only).
+ (void)setShowsDockIcon:(BOOL)showsDockIcon;

+ (void)activateApp;
/// Asks the system to reopen this app, which makes UIKit create a new window.
+ (void)reopenApp;
+ (void)terminateApp;

/// Shows the first-close alert as a modal panel.
///
/// The alert has two buttons and a checkbox. `hideDockIcon` is set to the
/// checkbox's state when the result is KeepInMenuBar.
+ (MDKFirstCloseResult)runFirstClosePromptWithMessage:(NSString *)message
                                      informativeText:(NSString *)informativeText
                                    keepButtonTitle:(NSString *)keepButtonTitle
                                    quitButtonTitle:(NSString *)quitButtonTitle
                                   hideDockIconTitle:(NSString *)hideDockIconTitle
                                 hideDockIconDefault:(BOOL)hideDockIconDefault
                                        hideDockIcon:(BOOL *)hideDockIcon;

@end

NS_ASSUME_NONNULL_END
