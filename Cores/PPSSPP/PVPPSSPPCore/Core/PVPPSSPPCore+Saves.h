//
//  PVPPSSPP+Saves.h
//  PVPPSSPP
//
//  Created by Joseph Mattiello on 11/1/18.
//  Copyright © 2021 Provenance. All rights reserved.
//

#import "PVPPSSPPCore.h"

NS_ASSUME_NONNULL_BEGIN

@interface PVPPSSPPCoreBridge (Saves)
- (void)processPendingStateLoads;
- (void)cancelPendingStateLoads;

@end

NS_ASSUME_NONNULL_END
