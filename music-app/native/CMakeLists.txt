cmake_minimum_required(VERSION 3.10)
project(pmdwav C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 14)
set(CMAKE_CXX_STANDARD_REQUIRED OFF)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

# 古いコードなので警告は全部黙らせる
set(CMAKE_C_FLAGS   "${CMAKE_C_FLAGS} -O3 -w -fvisibility=hidden")
set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS} -O3 -w -fvisibility=hidden -Wno-c++11-narrowing -Wno-error")

set(PM ${CMAKE_CURRENT_SOURCE_DIR}/pmdmini)

add_library(pmdwav SHARED
    pmd_wav.c
    midsynth.c
    dew.c
    bfm.c
    gba.c
    chip.cpp
    gme/Blip_Buffer.cpp
    gme/Classic_Emu.cpp
    gme/Data_Reader.cpp
    gme/Dual_Resampler.cpp
    gme/Effects_Buffer.cpp
    gme/Fir_Resampler.cpp
    gme/Gme_File.cpp
    gme/M3u_Playlist.cpp
    gme/Multi_Buffer.cpp
    gme/Music_Emu.cpp
    gme/Snes_Spc.cpp
    gme/Spc_Cpu.cpp
    gme/Spc_Dsp.cpp
    gme/Spc_Emu.cpp
    gme/Spc_Filter.cpp
    gme/gme.cpp
    mdrv2.cpp
    pc98drv.cpp
    x86emu.cpp
    ${PM}/pmdmini.c
    ${PM}/fmgen/file.cpp
    ${PM}/fmgen/fmtimer.cpp
    ${PM}/fmgen/opna.cpp
    ${PM}/fmgen/fmgen.cpp
    ${PM}/fmgen/opm.cpp
    ${PM}/fmgen/psg.cpp
    ${PM}/pmdwin/opnaw.cpp
    ${PM}/pmdwin/p86drv.cpp
    ${PM}/pmdwin/pmdwin.cpp
    ${PM}/pmdwin/ppsdrv.cpp
    ${PM}/pmdwin/ppz8l.cpp
    ${PM}/pmdwin/table.cpp
    ${PM}/pmdwin/util.cpp
)

# ファミコン(.nsf) は NSFPlay（nsfplay/readme.txt: 自由に再利用可）。game-music-emu は .spc だけに使う
set(NP ${CMAKE_CURRENT_SOURCE_DIR}/nsfplay)
file(GLOB_RECURSE NSFPLAY_SRC ${NP}/xgm/*.cpp ${NP}/xgm/*.c)
add_library(nsfp STATIC ${NSFPLAY_SRC} ${NP}/vcm/group.cpp ${NP}/vcm/value.cpp ${NP}/fileutil_android.cpp)
set_target_properties(nsfp PROPERTIES CXX_STANDARD 17 CXX_STANDARD_REQUIRED ON)
target_link_libraries(pmdwav nsfp)

# game-music-emu 用（Android はリトルエンディアン）
target_compile_definitions(pmdwav PRIVATE BLARGG_LITTLE_ENDIAN=1)

target_include_directories(pmdwav PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${PM}
    ${PM}/fmgen
    ${PM}/pmdwin
)

# Android 15 以降の16KBページ端末でも読み込めるようにする
target_link_options(pmdwav PRIVATE -Wl,-z,max-page-size=16384)

# midsynth.c (sinf/tanhf など)
target_link_libraries(pmdwav m)
