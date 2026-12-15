//
//  PVTGBDualCPP.h
//
//
//  Created by Joseph Mattiello on 5/30/24.
//

#ifndef PVTGBDualCPP_h
#define PVTGBDualCPP_h

#import <Foundation/Foundation.h>

#if __has_include(<libtgbdual/libtgbdual.h>)
#include <libtgbdual/libtgbdual.h>
#else
#include <libtgbdual.h>
#endif

#define TGBDUAL_PITCH_SHIFT  1
#define NUMBER_OF_PADS       2
#define NUMBER_OF_PAD_INPUTS 16

static uint16_t _gb_pad[NUMBER_OF_PADS][NUMBER_OF_PAD_INPUTS];

#endif /* PVTGBDualCPP_h */
