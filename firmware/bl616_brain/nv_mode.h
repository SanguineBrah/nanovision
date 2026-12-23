// The video mode the brain drives (as tools/gp_asm.py's mode constants): 1920 x 1080 HDMI, or with NV_LCD
// defined the LCD build's 800 x 480 (build.tcl lcd; see the wiki page Building). The engine's grid is W/CELL x H/CELL.
#pragma once

#ifdef NV_LCD
#define NV_W 800
#define NV_H 480
#else
#define NV_W 1920
#define NV_H 1080
#endif
// the LCD in cells of 2 x 2 px (build.tcl lcd: `define CELL2), HDMI 4 x 4
#ifdef NV_LCD
#define NV_CELL 2
#else
#define NV_CELL 4
#endif
#define NV_C4 (4 / NV_CELL)   // cells / rows per 4 px (host_gp.py's C4)
#define NV_GW (NV_W / NV_CELL)
#define NV_GH ((NV_H + NV_CELL - 1) / NV_CELL)
