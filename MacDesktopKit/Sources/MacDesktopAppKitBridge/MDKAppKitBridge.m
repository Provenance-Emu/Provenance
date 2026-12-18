#import "MDKAppKitBridge.h"

#import <CoreGraphics/CoreGraphics.h>

// A UIKit target cannot import AppKit, so the AppKit methods used here are declared by hand and
// the classes are looked up by name at run time. Everything named is public AppKit API. When
// AppKit is not loaded (iPhone, iPad, Apple TV, Vision Pro) every lookup returns Nil and each
// method returns early.

@protocol MDKNSImage <NSObject>
+ (nullable id<MDKNSImage>)imageWithSystemSymbolName:(NSString *)name
                            accessibilityDescription:(nullable NSString *)description;
- (void)setTemplate:(BOOL)isTemplate;
@end

@protocol MDKNSMenuItem <NSObject>
+ (id<MDKNSMenuItem>)separatorItem;
- (instancetype)initWithTitle:(NSString *)title action:(nullable SEL)action keyEquivalent:(NSString *)key;
- (void)setTarget:(nullable id)target;
- (void)setEnabled:(BOOL)enabled;
- (void)setState:(NSInteger)state;
- (void)setTag:(NSInteger)tag;
- (NSInteger)tag;
@end

@protocol MDKNSMenu <NSObject>
- (instancetype)initWithTitle:(NSString *)title;
- (void)setAutoenablesItems:(BOOL)autoenables;
- (void)removeAllItems;
- (void)addItem:(id<MDKNSMenuItem>)item;
@end

@protocol MDKNSStatusBarButton <NSObject>
- (void)setImage:(nullable id<MDKNSImage>)image;
- (void)setTitle:(NSString *)title;
- (void)setToolTip:(nullable NSString *)toolTip;
@end

@protocol MDKNSStatusItem <NSObject>
- (nullable id<MDKNSStatusBarButton>)button;
- (void)setMenu:(nullable id<MDKNSMenu>)menu;
@end

@protocol MDKNSStatusBar <NSObject>
+ (id<MDKNSStatusBar>)systemStatusBar;
- (id<MDKNSStatusItem>)statusItemWithLength:(CGFloat)length;
- (void)removeStatusItem:(id<MDKNSStatusItem>)item;
@end

@protocol MDKNSApplication <NSObject>
+ (id<MDKNSApplication>)sharedApplication;
- (void)activateIgnoringOtherApps:(BOOL)flag;
- (void)terminate:(nullable id)sender;
- (BOOL)setActivationPolicy:(NSInteger)policy;
- (NSInteger)activationPolicy;
@end

@protocol MDKNSWorkspace <NSObject>
+ (id<MDKNSWorkspace>)sharedWorkspace;
- (void)openApplicationAtURL:(NSURL *)url
               configuration:(id)configuration
           completionHandler:(nullable void (^)(id _Nullable app, NSError *_Nullable error))handler;
@end

@protocol MDKNSWorkspaceOpenConfiguration <NSObject>
+ (instancetype)configuration;
- (void)setActivates:(BOOL)activates;
@end

@protocol MDKNSButton <NSObject>
- (void)setTitle:(NSString *)title;
- (void)setState:(NSInteger)state;
- (NSInteger)state;
@end

@protocol MDKNSAlert <NSObject>
- (instancetype)init;
- (void)setMessageText:(NSString *)text;
- (void)setInformativeText:(NSString *)text;
- (id<MDKNSButton>)addButtonWithTitle:(NSString *)title;
- (void)setShowsSuppressionButton:(BOOL)shows;
- (nullable id<MDKNSButton>)suppressionButton;
- (NSInteger)runModal;
@end

static const CGFloat MDKVariableStatusItemLength = -1.0;  // NSVariableStatusItemLength
static const NSInteger MDKControlStateOn = 1;              // NSControlStateValueOn
static const NSInteger MDKControlStateOff = 0;             // NSControlStateValueOff
static const NSInteger MDKActivationPolicyRegular = 0;     // NSApplicationActivationPolicyRegular
static const NSInteger MDKActivationPolicyAccessory = 1;   // NSApplicationActivationPolicyAccessory
static const NSInteger MDKAlertFirstButtonReturn = 1000;   // NSAlertFirstButtonReturn

@implementation MDKMenuEntry

- (instancetype)initWithTitle:(NSString *)title
                      enabled:(BOOL)enabled
                      checked:(BOOL)checked
                       action:(nullable void (^)(void))action {
    if ((self = [super init])) {
        _title = [title copy];
        _enabled = enabled;
        _checked = checked;
        _action = [action copy];
    }
    return self;
}

+ (instancetype)separator {
    return [[self alloc] initWithTitle:@"" enabled:NO checked:NO action:nil];
}

@end

@interface MDKAppKitBridge ()
@property (nonatomic, strong, nullable) id<MDKNSStatusItem> statusItem;
@property (nonatomic, strong, nullable) id<MDKNSMenu> menu;
@property (nonatomic, copy) NSArray<MDKMenuEntry *> *entries;
@end

@implementation MDKAppKitBridge

+ (MDKAppKitBridge *)shared {
    static MDKAppKitBridge *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [[MDKAppKitBridge alloc] init];
        shared.entries = @[];
    });
    return shared;
}

+ (BOOL)isAvailable {
    return NSClassFromString(@"NSApplication") != Nil && NSClassFromString(@"NSStatusBar") != Nil;
}

+ (BOOL)hasStatusItem {
    return [self shared].statusItem != nil;
}

+ (BOOL)installStatusItemWithSymbolName:(NSString *)symbolName toolTip:(NSString *)toolTip {
    MDKAppKitBridge *bridge = [self shared];
    if (bridge.statusItem != nil) {
        return YES;
    }
    Class<MDKNSStatusBar> statusBar = NSClassFromString(@"NSStatusBar");
    Class menuClass = NSClassFromString(@"NSMenu");
    if (statusBar == Nil || menuClass == Nil) {
        return NO;
    }
    id<MDKNSStatusItem> item = [[statusBar systemStatusBar] statusItemWithLength:MDKVariableStatusItemLength];
    if (item == nil) {
        return NO;
    }
    id<MDKNSStatusBarButton> button = [item button];
    Class<MDKNSImage> imageClass = NSClassFromString(@"NSImage");
    id<MDKNSImage> image = [imageClass imageWithSystemSymbolName:symbolName accessibilityDescription:toolTip];
    if (image != nil) {
        // A template image follows the menu bar's light, dark and highlighted colours.
        [image setTemplate:YES];
        [button setImage:image];
    } else {
        [button setTitle:toolTip];
    }
    [button setToolTip:toolTip];

    id<MDKNSMenu> menu = [(id<MDKNSMenu>)[menuClass alloc] initWithTitle:toolTip];
    // Rows are enabled by MDKMenuEntry.enabled, not by AppKit's responder-chain validation.
    [menu setAutoenablesItems:NO];
    [item setMenu:menu];
    bridge.statusItem = item;
    bridge.menu = menu;
    [bridge rebuildMenu];
    return YES;
}

+ (void)removeStatusItem {
    MDKAppKitBridge *bridge = [self shared];
    if (bridge.statusItem == nil) {
        return;
    }
    Class<MDKNSStatusBar> statusBar = NSClassFromString(@"NSStatusBar");
    [[statusBar systemStatusBar] removeStatusItem:bridge.statusItem];
    bridge.statusItem = nil;
    bridge.menu = nil;
}

+ (void)setStatusMenuEntries:(NSArray<MDKMenuEntry *> *)entries {
    MDKAppKitBridge *bridge = [self shared];
    bridge.entries = entries;
    [bridge rebuildMenu];
}

- (void)rebuildMenu {
    if (self.menu == nil) {
        return;
    }
    Class<MDKNSMenuItem> itemClass = NSClassFromString(@"NSMenuItem");
    [self.menu removeAllItems];
    [self.entries enumerateObjectsUsingBlock:^(MDKMenuEntry *entry, NSUInteger index, BOOL *stop) {
        if (entry.title.length == 0) {
            [self.menu addItem:[itemClass separatorItem]];
            return;
        }
        BOOL actionable = entry.enabled && entry.action != nil;
        id<MDKNSMenuItem> item = [(id<MDKNSMenuItem>)[(Class)itemClass alloc]
            initWithTitle:entry.title
                   action:actionable ? @selector(menuItemChosen:) : NULL
            keyEquivalent:@""];
        [item setTarget:actionable ? self : nil];
        [item setEnabled:actionable];
        [item setState:entry.checked ? MDKControlStateOn : MDKControlStateOff];
        [item setTag:(NSInteger)index];
        [self.menu addItem:item];
    }];
}

- (void)menuItemChosen:(id<MDKNSMenuItem>)sender {
    NSInteger index = [sender tag];
    if (index < 0 || index >= (NSInteger)self.entries.count) {
        return;
    }
    void (^action)(void) = self.entries[(NSUInteger)index].action;
    if (action != nil) {
        action();
    }
}

+ (void)setShowsDockIcon:(BOOL)showsDockIcon {
    Class<MDKNSApplication> application = NSClassFromString(@"NSApplication");
    if (application == Nil) {
        return;
    }
    NSInteger policy = showsDockIcon ? MDKActivationPolicyRegular : MDKActivationPolicyAccessory;
    id<MDKNSApplication> app = [application sharedApplication];
    if ([app activationPolicy] != policy) {
        [app setActivationPolicy:policy];
    }
}

+ (void)activateApp {
    Class<MDKNSApplication> application = NSClassFromString(@"NSApplication");
    [[application sharedApplication] activateIgnoringOtherApps:YES];
}

+ (void)reopenApp {
    Class<MDKNSWorkspace> workspace = NSClassFromString(@"NSWorkspace");
    Class<MDKNSWorkspaceOpenConfiguration> configurationClass = NSClassFromString(@"NSWorkspaceOpenConfiguration");
    if (workspace == Nil || configurationClass == Nil) {
        [self activateApp];
        return;
    }
    id<MDKNSWorkspaceOpenConfiguration> configuration = [configurationClass configuration];
    [configuration setActivates:YES];
    [[workspace sharedWorkspace] openApplicationAtURL:NSBundle.mainBundle.bundleURL
                                        configuration:configuration
                                    completionHandler:nil];
}

+ (void)terminateApp {
    Class<MDKNSApplication> application = NSClassFromString(@"NSApplication");
    [[application sharedApplication] terminate:nil];
}

+ (MDKFirstCloseResult)runFirstClosePromptWithMessage:(NSString *)message
                                      informativeText:(NSString *)informativeText
                                      keepButtonTitle:(NSString *)keepButtonTitle
                                      quitButtonTitle:(NSString *)quitButtonTitle
                                    hideDockIconTitle:(NSString *)hideDockIconTitle
                                  hideDockIconDefault:(BOOL)hideDockIconDefault
                                         hideDockIcon:(BOOL *)hideDockIcon {
    Class alertClass = NSClassFromString(@"NSAlert");
    if (alertClass == Nil) {
        return MDKFirstCloseResultUnavailable;
    }
    // A windowless app has to be frontmost for its alert to be seen.
    [self activateApp];
    id<MDKNSAlert> alert = [(id<MDKNSAlert>)[alertClass alloc] init];
    [alert setMessageText:message];
    [alert setInformativeText:informativeText];
    [alert addButtonWithTitle:keepButtonTitle];
    [alert addButtonWithTitle:quitButtonTitle];
    // The suppression checkbox is the one checkbox NSAlert offers without an accessory view.
    [alert setShowsSuppressionButton:YES];
    id<MDKNSButton> checkbox = [alert suppressionButton];
    [checkbox setTitle:hideDockIconTitle];
    [checkbox setState:hideDockIconDefault ? MDKControlStateOn : MDKControlStateOff];

    NSInteger response = [alert runModal];
    if (response == MDKAlertFirstButtonReturn) {
        if (hideDockIcon != NULL) {
            *hideDockIcon = checkbox != nil ? [checkbox state] == MDKControlStateOn : hideDockIconDefault;
        }
        return MDKFirstCloseResultKeepInMenuBar;
    }
    return MDKFirstCloseResultQuit;
}

@end
