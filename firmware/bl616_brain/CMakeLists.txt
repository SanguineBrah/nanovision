cmake_minimum_required(VERSION 3.15)

find_package(bouffalo_sdk REQUIRED HINTS $ENV{BL_SDK_BASE})

sdk_add_include_directories(.)
target_sources(app PRIVATE brain.c music.c audio.c attr_search.c spectral.c ca_search.c osc.c tone.c beat.c metre.c gp_dir.c div64.c memcpy_small.c mathf.c)
# no start-up banner (main.c: printf / puts no-ops, the bl_show_* functions wrapped to empty ones)
sdk_add_compile_definitions(-DCONFIG_BOARD_SHOW_LOG_DISABLE)
# the LCD build's brain (800 x 480, nv_mode.h): NV_VIDEO=lcd in the environment; the 720p build's (the HDMI brain, its
# output a frame later): NV_VIDEO=hd720 -- a fresh build directory when switching modes (CMake reads it at configure time)
if("$ENV{NV_VIDEO}" STREQUAL "lcd")
    sdk_add_compile_definitions(-DNV_LCD)
elseif("$ENV{NV_VIDEO}" STREQUAL "hd720")
    sdk_add_compile_definitions(-DNV_HD720)
endif()
# a size test (main.c nv_pad): NV_PAD_KB=<kB> in the environment links that much constant data (a fresh build
# directory when switching, as for NV_VIDEO)
if(NOT "$ENV{NV_PAD_KB}" STREQUAL "")
    sdk_add_compile_definitions(-DNV_PAD_KB=$ENV{NV_PAD_KB})
endif()
# 64-bit division: div64.c (compact, exact) in place of libgcc's
sdk_add_link_options(-Wl,--wrap=__udivdi3 -Wl,--wrap=__divdi3)
# memcpy: memcpy_small.c (compact)
sdk_add_link_options(-Wl,--wrap=memcpy)
# no heap (main.c: nothing allocates)
sdk_add_link_options(-Wl,--wrap=mem_manager_init -Wl,--wrap=mm_register_heap -Wl,--wrap=mm_heap_set_any_alloc_order -Wl,--wrap=kfree_size)
# the banner's chip info only (main.c)
sdk_add_link_options(-Wl,--wrap=bflb_efuse_get_device_info)
sdk_add_link_options(-Wl,--wrap=printf -Wl,--wrap=puts -Wl,--wrap=bl_show_component_version -Wl,--wrap=bl_show_chipinfo -Wl,--wrap=bl_show_flashinfo)
# smaller prologues / epilogues in our code (shared save / restore routines): no arithmetic changes
set_source_files_properties(main.c mathf.c div64.c brain.c music.c audio.c attr_search.c spectral.c ca_search.c osc.c tone.c beat.c metre.c gp_dir.c
    PROPERTIES COMPILE_OPTIONS "-msave-restore")   # (our sources only: the SDK's board code runs flash set-up from RAM)
sdk_add_compile_options("SHELL:-include ${CMAKE_CURRENT_SOURCE_DIR}/nv_quiet.h")
sdk_set_main_file(main.c)

project(nanovision_brain)
