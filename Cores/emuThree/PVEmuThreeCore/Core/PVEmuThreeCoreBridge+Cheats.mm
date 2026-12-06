#import "PVEmuThreeCoreBridge.h"
#import <Foundation/Foundation.h>

#import "CitraWrapper.h"
@import PVLoggingObjC;

@implementation PVEmuThreeCoreBridge (Cheats)
#pragma mark - Cheats
- (BOOL)setCheat:(NSString *)code setType:(NSString *)type setCodeType: (NSString *)codeType
        setIndex:(UInt8)cheatIndex setEnabled:(BOOL)enabled  error:(NSError**)error {
    if (!enabled)
        return true;
    DLOG(@"Received Cheat %s", [code UTF8String]);
    NSArray *codes = [code componentsSeparatedByString:@"+"];
    NSString *cheatCode = @"";
    int index=1;
    bool skip=false;
    for (id hex in codes) {
        if ([hex containsString:@"["])
            skip=true;
        if (!skip) {
            if (index % 2 == 0)
                cheatCode = [NSString stringWithFormat:@"%@ %@\n", cheatCode, hex];
            else
                cheatCode = [NSString stringWithFormat:@"%@%@", cheatCode, hex];
            index+=1;
        }
        if ([hex containsString:@"]"])
            skip=false;

    }
    DLOG(@"Parsed Cheat %s", [cheatCode UTF8String]);
    [CitraWrapper.sharedInstance addCheat:cheatCode];
    return true;
}
@end
